import Foundation
import Charts
import ImageIO
import SwiftData
import SwiftUI
@preconcurrency import UIKit

extension Notification.Name {
    static let searchLibraryTag = Notification.Name("RedFruitTracker.searchLibraryTag")
    static let applyLibraryTagSearch = Notification.Name("RedFruitTracker.applyLibraryTagSearch")
}

struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("redFruitTracker.lastFileBackupTimestamp") private var lastFileBackupTimestamp = 0.0
    @AppStorage(AutomaticFileBackupService.statusKey) private var automaticBackupStatus = "尚未设置备份目录"
    @AppStorage("redFruitTracker.automaticFileBackupFailureAcknowledged") private var acknowledgedAutomaticBackupFailure = ""

    @State private var selectedTab = 0
    @State private var isShowingAdd = false
    @State private var fileBackupFeedback: String?
    @State private var isCreatingBackup = false
    @State private var manualExport: BackupDestination.ExportFile?
    @State private var needsManualExportLocation = false
    @State private var isImportingBackup = false
    @State private var backupSettings: BackupDestination?
    @State private var backupSuccessMessage: String?
    @State private var backupSuccessTask: Task<Void, Never>?
    @State private var clipboardFeedback: String?
    @State private var clipboardImportURL: URL?
    @State private var clipboardImportStatus = ""
    @State private var clipboardImportProgress = 0.05
    @State private var clipboardImportIsComplete = false
    @State private var pendingShareURL: URL?
    @State private var presentedShareURL: URL?
    @State private var pendingShareRetryToken = 0
    @State private var statsNavigationToken = UUID()
    @State private var requestedSeriesOpenID: String?

    var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView(
                requestedSeriesID: $requestedSeriesOpenID,
                pendingShareURL: pendingShareURL,
                onAdd: { isShowingAdd = true },
                onImportFromClipboard: importClipboardShare,
                onExportBackup: exportBackup,
                onImportBackup: { isImportingBackup = true },
                onBackupSettings: { backupSettings = $0 }
            )
            .tabItem {
                Label("书架", systemImage: "books.vertical.fill")
            }
            .tag(0)

            StatsView { sourceID in
                requestedSeriesOpenID = sourceID
                selectedTab = 0
            }
                .id(statsNavigationToken)
                .tabItem {
                    Label("统计", systemImage: "chart.xyaxis.line")
                }
                .tag(1)
        }
        .overlay {
            clipboardImportOverlay
        }
        .overlay(alignment: .top) {
            if let backupSuccessMessage {
                HStack(spacing: 9) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(backupSuccessMessage)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(.quaternary, lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
                .accessibilityIdentifier("backup-success-toast")
            }
        }
        .sheet(isPresented: $isShowingAdd, onDismiss: refreshPendingShare) {
            AddSeriesView(initialURL: pendingShareURL, autoSaveInitialURL: presentedShareURL != nil) {
                if let pendingShareURL {
                    ShareInbox.remove(pendingShareURL)
                }
                presentedShareURL = nil
            }
        }
        .task {
            refreshPendingShare()
            schedulePendingShareRetry()
            AutomaticFileBackupService.scheduleNextRun()
            await AutomaticFileBackupService.runIfDue(context: modelContext)
            presentAutomaticBackupFailureIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshPendingShare()
                schedulePendingShareRetry()
                AutomaticFileBackupService.scheduleNextRun()
                Task { @MainActor in
                    await AutomaticFileBackupService.runIfDue(context: modelContext)
                    presentAutomaticBackupFailureIfNeeded()
                }
            }
        }
        .onChange(of: selectedTab) { _, newTab in
            if newTab == 1 {
                statsNavigationToken = UUID()
            }
        }
        .onOpenURL { callbackURL in
            if let sharedURL = ShareRoute.sharedURL(from: callbackURL) {
                ShareInbox.enqueue(sharedURL)
            }
            refreshPendingShare()
            schedulePendingShareRetry()
        }
        .onReceive(NotificationCenter.default.publisher(for: .searchLibraryTag)) { notification in
            guard let tag = notification.object as? String else { return }
            selectedTab = 0
            NotificationCenter.default.post(name: .applyLibraryTagSearch, object: tag)
        }
        .sheet(isPresented: $isImportingBackup) {
            BackupDocumentPicker { result in
                Task { @MainActor in
                    isImportingBackup = false
                    importBackup(result)
                }
            }
        }
        .sheet(item: $manualExport) { export in
            BackupDocumentPicker(mode: .export(export.url)) { result in
                manualExport = nil
                export.discard()
                switch result {
                case .success:
                    completeManualBackup(at: export.date)
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled {
                        fileBackupFeedback = "导出失败。\(error.localizedDescription)"
                    }
                }
            }
            .interactiveDismissDisabled()
        }
        .sheet(item: $backupSettings, onDismiss: { needsManualExportLocation = false }) { destination in
            BackupSettingsView(destination: destination)
        }
        .alert("文件备份与恢复", isPresented: Binding(
            get: { fileBackupFeedback != nil },
            set: {
                guard !$0 else { return }
                if let fileBackupFeedback, fileBackupFeedback.hasPrefix("自动备份失败：") {
                    acknowledgedAutomaticBackupFailure = automaticBackupStatus
                }
                fileBackupFeedback = nil
            }
        )) {
            Button("好", role: .cancel) { fileBackupFeedback = nil }
        } message: {
            Text(fileBackupFeedback ?? "")
        }
        .alert("剪贴板导入", isPresented: Binding(
            get: { clipboardFeedback != nil },
            set: { if !$0 { clipboardFeedback = nil } }
        )) {
            Button("好", role: .cancel) { clipboardFeedback = nil }
        } message: {
            Text(clipboardFeedback ?? "")
        }
    }

    @MainActor
    private func exportBackup() {
        guard !isCreatingBackup, manualExport == nil else { return }
        isCreatingBackup = true
        Task { @MainActor in
            defer { isCreatingBackup = false }
            do {
                let archive = try LibraryBackupArchive.export(from: modelContext)
                if BackupDestination.manual.isConfigured, !needsManualExportLocation {
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try BackupDestination.manual.write(archive)
                        }.value
                        completeManualBackup(at: archive.exportedAt)
                        return
                    } catch {
                        needsManualExportLocation = true
                    }
                }
                manualExport = try await Task.detached(priority: .userInitiated) {
                    try BackupDestination.manual.prepareBackupForSaving(archive)
                }.value
            } catch {
                fileBackupFeedback = "导出失败。\(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func completeManualBackup(at date: Date) {
        lastFileBackupTimestamp = date.timeIntervalSince1970
        showBackupSuccessToast("备份成功")
    }

    @MainActor
    private func showBackupSuccessToast(_ message: String) {
        backupSuccessTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            backupSuccessMessage = message
        }
        backupSuccessTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, backupSuccessMessage == message else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                backupSuccessMessage = nil
            }
        }
    }

    @MainActor
    private func presentAutomaticBackupFailureIfNeeded() {
        guard automaticBackupStatus.hasPrefix("自动备份失败："),
              automaticBackupStatus != acknowledgedAutomaticBackupFailure,
              fileBackupFeedback == nil else { return }
        fileBackupFeedback = automaticBackupStatus
    }

    @MainActor
    private func importClipboardShare() {
        let pasteboard = UIPasteboard.general
        let clipboardText = [
            pasteboard.string,
            pasteboard.strings?.joined(separator: "\n"),
            pasteboard.url?.absoluteString
        ]
        .compactMap { $0 }
        .joined(separator: "\n")

        guard let url = ClipboardShareDetector.redFruitURL(in: clipboardText) else {
            clipboardFeedback = "剪贴板中没有可识别的红果漫剧链接。"
            return
        }

        clipboardImportStatus = "正在读取分享链接…"
        clipboardImportProgress = 0.08
        clipboardImportIsComplete = false
        clipboardImportURL = url
    }

    @ViewBuilder
    private var clipboardImportOverlay: some View {
        if let url = clipboardImportURL {
            ZStack {
                Color.black.opacity(0.14)
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    if clipboardImportIsComplete {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.green)
                    } else {
                        ProgressView(value: clipboardImportProgress)
                            .progressViewStyle(.linear)
                            .frame(width: 190)
                    }

                    Text(clipboardImportStatus)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity)
                }
                .padding(18)
                .frame(width: 260)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    AddSeriesView(
                        initialURL: url,
                        autoSaveInitialURL: true,
                        compactAutoImport: true,
                        onCompactAutoImportProgress: { message, progress in
                            clipboardImportStatus = message
                            clipboardImportProgress = progress
                        },
                        onCompactAutoImportFinished: { message in
                            finishClipboardImport(message, for: url)
                        }
                    ) {}
                    .id(url.absoluteString)
                    .frame(width: 1, height: 1)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .transition(.opacity)
            .zIndex(10)
        }
    }

    @MainActor
    private func finishClipboardImport(_ message: String, for url: URL) {
        clipboardImportStatus = message
        clipboardImportProgress = 1
        clipboardImportIsComplete = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard clipboardImportURL == url else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                clipboardImportURL = nil
                clipboardImportIsComplete = false
            }
        }
    }

    @MainActor
    private func importBackup(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                fileBackupFeedback = "恢复失败：\(error.localizedDescription)"
            }
        case .success(let url):
            let didAccess = url.startAccessingSecurityScopedResource()
            Task { @MainActor in
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    let archive = try await Task.detached(priority: .userInitiated) {
                        let archive = try LibraryBackupArchive.decode(Data(contentsOf: url, options: .mappedIfSafe))
                        archive.restoreCoverImages()
                        return archive
                    }.value
                    do {
                        try archive.restore(into: modelContext)
                        try modelContext.saveAndNotifyCloudBackup()
                    } catch {
                        modelContext.rollback()
                        throw error
                    }
                    RecentSeriesWidgetSnapshot.refresh(context: modelContext)
                    fileBackupFeedback = "已合并恢复备份。原有记录保持不变，备份中缺少的作品及其季集、评分、评价、截图和提醒已补回。"
                } catch {
                    fileBackupFeedback = "恢复失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func refreshPendingShare() {
        let nextURL = ShareInbox.firstURL()
        pendingShareURL = nextURL
        guard let nextURL,
              presentedShareURL != nextURL,
              !isShowingAdd else {
            if nextURL == nil {
                presentedShareURL = nil
            }
            return
        }

        selectedTab = 0
        presentedShareURL = nextURL
        // Let the scene finish foregrounding before presenting a sheet. This
        // avoids the share extension's handoff animation dismissing the sheet
        // in the same run loop as the URL callback.
        Task { @MainActor in
            await Task.yield()
            guard ShareInbox.firstURL() == nextURL,
                  presentedShareURL == nextURL,
                  !isShowingAdd else { return }
            isShowingAdd = true
        }

    }

    private func schedulePendingShareRetry() {
        pendingShareRetryToken &+= 1
        schedulePendingShareRetry(token: pendingShareRetryToken, attempt: 0)
    }

    private func schedulePendingShareRetry(token: Int, attempt: Int) {
        guard attempt < 5 else { return }

        // App Groups are eventually consistent across the extension and host
        // processes. A delayed read covers the handoff where iOS foregrounds
        // the app before the shared defaults store has refreshed.
        let delay = 0.25 * Double(attempt + 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard token == pendingShareRetryToken, !isShowingAdd else { return }
            refreshPendingShare()
            if !isShowingAdd {
                schedulePendingShareRetry(token: token, attempt: attempt + 1)
            }
        }
    }
}

private struct BackupSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @AppStorage(AutomaticFileBackupService.statusKey) private var automaticStatus = "尚未设置备份位置"
    @AppStorage("redFruitTracker.lastFileBackupTimestamp") private var lastFileBackupTimestamp = 0.0

    let destination: BackupDestination
    @State private var preparedBackup: BackupDestination.ExportFile?
    @State private var isSelectingBackup = false
    @State private var pendingSelection: BackupDestination.SavedFile?
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("当前保存位置") {
                    Text(destination.locationName ?? "尚未设置")
                    if destination == .automatic, destination.isConfigured {
                        Text(automaticStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("选择已有备份文件") {
                        errorMessage = nil
                        isSelectingBackup = true
                    }
                    .accessibilityIdentifier("backup-choose-location")
                    Button("存放一份新备份", action: prepareBackup)
                } footer: {
                    Text("在 iCloud 云盘的 \(destination.suggestedFolderName) 中点选实际的 JSON 文件。之后会持续更新选中的文件。")
                }

                if let pendingSelection {
                    Section("本次选定") {
                        Text(pendingSelection.name)
                    }
                }

                if destination == .automatic {
                    Section {
                        Text("每天由 iOS 安排备份。打开 App 时会补做当天尚未完成的备份。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if isWorking {
                    ProgressView()
                }

                if let statusMessage {
                    Label(statusMessage, systemImage: "checkmark.circle")
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("backup-location-error")
                }
            }
            .disabled(isWorking)
            .navigationTitle(destination.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isWorking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: confirmSelection)
                        .disabled(isWorking || pendingSelection == nil)
                }
            }
        }
        .interactiveDismissDisabled(isWorking || pendingSelection != nil)
        .sheet(item: $preparedBackup) { backup in
            BackupDocumentPicker(mode: .export(backup.url)) { result in
                preparedBackup = nil
                backup.discard()
                switch result {
                case .success:
                    if destination == .manual {
                        lastFileBackupTimestamp = backup.date.timeIntervalSince1970
                    }
                    statusMessage = "备份已存放。点「选择已有备份文件」可关联这份备份。"
                case .failure(let error):
                    showError(error)
                }
            }
            .interactiveDismissDisabled()
        }
        .sheet(isPresented: $isSelectingBackup) {
            BackupDocumentPicker(mode: .selectBackup) { result in
                defer { isSelectingBackup = false }
                do {
                    let selected = try result.get()
                    pendingSelection = nil
                    pendingSelection = try destination.captureSavedFile(selected)
                    statusMessage = nil
                } catch {
                    showError(error)
                }
            }
            .interactiveDismissDisabled()
        }
    }

    private func prepareBackup() {
        errorMessage = nil
        statusMessage = nil
        isWorking = true
        let target = destination
        Task { @MainActor in
            defer { isWorking = false }
            do {
                let archive = try LibraryBackupArchive.export(from: modelContext)
                preparedBackup = try await Task.detached(priority: .userInitiated) {
                    try target.prepareBackupForSaving(archive)
                }.value
            } catch {
                showError(error)
            }
        }
    }

    private func confirmSelection() {
        guard let pendingSelection else { return }
        errorMessage = nil
        isWorking = true
        let target = destination
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try target.confirmSavedFile(pendingSelection)
                }.value
                if target == .automatic {
                    AutomaticFileBackupService.scheduleNextRun()
                }
                dismiss()
            } catch {
                errorMessage = "持续更新位置设置失败。\(error.localizedDescription)"
            }
        }
    }

    private func showError(_ error: Error) {
        if (error as? CocoaError)?.code != .userCancelled {
            errorMessage = error.localizedDescription
        }
    }
}

private struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Binding var requestedSeriesID: String?

    @Query(sort: [
        SortDescriptor(\SeriesRecord.createdAt, order: .reverse),
        SortDescriptor(\SeriesRecord.sourceSeriesID)
    ])
    private var series: [SeriesRecord]

    @Query(sort: \SeasonRecord.seasonNumber)
    private var seasons: [SeasonRecord]

    @Query(sort: \PersonalRecord.updatedAt, order: .reverse)
    private var personalRecords: [PersonalRecord]

    let pendingShareURL: URL?
    let onAdd: () -> Void
    let onImportFromClipboard: () -> Void
    let onExportBackup: () -> Void
    let onImportBackup: () -> Void
    let onBackupSettings: (BackupDestination) -> Void

    @AppStorage("redFruitTracker.officialRatingTrendCleaned") private var didClearLegacyRatingTrend = false
    @State private var searchText = ""
    @State private var selectedTags = Set<String>()
    @State private var isShowingLibrarySearch = false
    @State private var isRefreshingAll = false
    @State private var refreshProgress = BatchRefreshProgress(total: 0)
    @State private var refreshTask: Task<Void, Never>?
    @State private var isStoppingRefresh = false
    @State private var refreshNotice: String?
    @State private var selectedSeries: SeriesRecord?
    @State private var seriesToDelete: SeriesRecord?
    @State private var deletionErrorMessage: String?

    private var visibleSeries: [SeriesRecord] {
        series.filter { item in
            let matchesText = LibrarySearch.matches(title: item.title, tags: item.tagsText, intro: item.intro, query: searchText)
            let matchesTags = selectedTags.isEmpty || selectedTags.allSatisfy { selectedTag in
                tagValues(item.tagsText).contains { availableTag in
                    availableTag.localizedCaseInsensitiveCompare(selectedTag) == .orderedSame
                }
            }
            return matchesText && matchesTags
        }
    }

    private var allTags: [String] {
        Array(Set(series.flatMap { tagValues($0.tagsText) })).sorted()
    }

    var body: some View {
        let seasonsBySeries = Dictionary(grouping: seasons, by: \.sourceSeriesID)
        let personalBySeries = Dictionary(
            personalRecords.map { ($0.sourceSeriesID, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        NavigationStack {
            Group {
                if visibleSeries.isEmpty {
                    VStack(spacing: 0) {
                        LibraryHeader(
                            searchText: $searchText,
                            isRefreshing: isRefreshingAll,
                            progress: refreshProgress,
                            isStopping: isStoppingRefresh,
                            onCancel: cancelRefresh,
                            onRefreshAll: refreshAllMetadata,
                            onExportBackup: onExportBackup,
                            onImportBackup: onImportBackup,
                            onBackupSettings: onBackupSettings,
                            onOpenSearch: { isShowingLibrarySearch = true },
                            selectedTags: $selectedTags
                        )
                        LibraryEmptyState(
                            isSearching: !searchText.isEmpty || !selectedTags.isEmpty,
                            onClipboardImport: onImportFromClipboard,
                            onCustomAdd: onAdd
                        )
                    }
                } else {
                    List {
                        LibraryHeader(
                            searchText: $searchText,
                            isRefreshing: isRefreshingAll,
                            progress: refreshProgress,
                            isStopping: isStoppingRefresh,
                            onCancel: cancelRefresh,
                            onRefreshAll: refreshAllMetadata,
                            onExportBackup: onExportBackup,
                            onImportBackup: onImportBackup,
                            onBackupSettings: onBackupSettings,
                            onOpenSearch: { isShowingLibrarySearch = true },
                            selectedTags: $selectedTags
                        )
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        if let pendingShareURL {
                            ShareImportBanner(url: pendingShareURL, onTap: onAdd)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }

                        ForEach(visibleSeries) { item in
                            SeriesCard(
                                series: item,
                                seasons: seasonsBySeries[item.sourceSeriesID] ?? [],
                                personal: personalBySeries[item.sourceSeriesID],
                                accessibilityIdentifier: "series-card-\(item.sourceSeriesID)",
                                onSelect: { selectedSeries = item }
                            )
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    seriesToDelete = item
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                .accessibilityIdentifier("delete-series-\(item.sourceSeriesID)")
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .padding(.top, 6)
                    .accessibilityIdentifier("library-list")
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .bottomTrailing) {
                if !visibleSeries.isEmpty {
                    Image(systemName: "plus")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 54, height: 54)
                        .background(.regularMaterial, in: Circle())
                        .overlay {
                            Circle()
                                .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
                        }
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                        .contentShape(Circle())
                        .gesture(
                            LongPressGesture(minimumDuration: 0.35, maximumDistance: 20)
                                .exclusively(before: TapGesture())
                                .onEnded { gesture in
                                    switch gesture {
                                    case .first(true):
                                        onAdd()
                                    case .second:
                                        onImportFromClipboard()
                                    default:
                                        break
                                    }
                                }
                        )
                        .accessibilityElement()
                        .accessibilityLabel("添加作品")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("add-series-button")
                        .padding(.trailing, 18)
                        .padding(.bottom, 16)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationDestination(item: $selectedSeries) { series in
                SeriesDetailView(series: series)
            }
            .navigationDestination(isPresented: $isShowingLibrarySearch) {
                LibraryTagSearchView(
                    searchText: $searchText,
                    tags: allTags,
                    selectedTags: $selectedTags,
                    matchingCount: visibleSeries.count
                )
            }
            .alert("删除这部漫剧？", isPresented: Binding(
                get: { seriesToDelete != nil },
                set: { if !$0 { seriesToDelete = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let seriesToDelete {
                        delete(seriesToDelete)
                    }
                    seriesToDelete = nil
                }
                Button("取消", role: .cancel) {
                    seriesToDelete = nil
                }
            } message: {
            Text("会同时删除这部作品的季、集、个人记录、公开资料快照、导入队列和预约提醒。")
            }
            .alert("删除失败", isPresented: Binding(
                get: { deletionErrorMessage != nil },
                set: { if !$0 { deletionErrorMessage = nil } }
            )) {
                Button("好", role: .cancel) {
                    deletionErrorMessage = nil
                }
            } message: {
                Text(deletionErrorMessage ?? "")
            }
            .alert("公开资料更新", isPresented: Binding(
                get: { refreshNotice != nil },
                set: { if !$0 { refreshNotice = nil } }
            )) {
                Button("好", role: .cancel) { refreshNotice = nil }
            } message: {
                Text(refreshNotice ?? "")
            }
            .task {
                clearLegacyRatingTrend()
                RecentSeriesWidgetSnapshot.refresh(series: series)
            }
            .onReceive(NotificationCenter.default.publisher(for: .applyLibraryTagSearch)) { notification in
                guard let tag = notification.object as? String else { return }
                searchText = "#\(tag)"
                selectedTags = [tag]
                selectedSeries = nil
                isShowingLibrarySearch = false
            }
            .onChange(of: requestedSeriesID) { _, sourceID in
                guard let sourceID,
                      let matchingSeries = series.first(where: { $0.sourceSeriesID == sourceID }) else { return }
                selectedSeries = matchingSeries
                requestedSeriesID = nil
            }
        }
    }

    private func delete(_ series: SeriesRecord) {
        do {
            let sourceID = series.sourceSeriesID
            let seasons = try modelContext.fetch(FetchDescriptor<SeasonRecord>(
                predicate: #Predicate<SeasonRecord> { $0.sourceSeriesID == sourceID }
            ))
            let episodes = try modelContext.fetch(FetchDescriptor<EpisodeRecord>(
                predicate: #Predicate<EpisodeRecord> { $0.sourceSeriesID == sourceID }
            ))
            let personal = try modelContext.fetch(FetchDescriptor<PersonalRecord>(
                predicate: #Predicate<PersonalRecord> { $0.sourceSeriesID == sourceID }
            ))
            let snapshots = try modelContext.fetch(FetchDescriptor<OfficialSnapshot>(
                predicate: #Predicate<OfficialSnapshot> { $0.sourceSeriesID == sourceID }
            ))
            let notifications = try modelContext.fetch(FetchDescriptor<UpdateNotificationRecord>(
                predicate: #Predicate<UpdateNotificationRecord> { $0.sourceSeriesID == sourceID }
            ))
            let knownURLs = Set(([series.sourceURL].compactMap { $0 } + seasons.compactMap(\.sourceURL))
                .map(CoverURLSelector.normalizedCacheKey(for:)))
            let inboxItems = try modelContext.fetch(FetchDescriptor<ImportInboxItem>())

            seasons.forEach { modelContext.delete($0) }
            episodes.forEach { modelContext.delete($0) }
            personal.forEach { modelContext.delete($0) }
            snapshots.forEach { modelContext.delete($0) }
            notifications.forEach { modelContext.delete($0) }
            inboxItems
                .filter { knownURLs.contains(CoverURLSelector.normalizedCacheKey(for: $0.originalURL)) }
                .forEach { modelContext.delete($0) }
            modelContext.delete(series)
            try modelContext.saveAndNotifyCloudBackup()
            RecentSeriesWidgetSnapshot.refresh(series: self.series.filter { $0.sourceSeriesID != sourceID })
        } catch {
            deletionErrorMessage = error.localizedDescription
        }
    }

    private func clearLegacyRatingTrend() {
        guard !didClearLegacyRatingTrend else { return }
        do {
            let snapshots = try modelContext.fetch(FetchDescriptor<OfficialSnapshot>())
            let legacySnapshots = snapshots.filter {
                $0.officialRating != nil || $0.officialRatingCount != nil
            }
            guard !legacySnapshots.isEmpty else {
                didClearLegacyRatingTrend = true
                return
            }
            legacySnapshots.forEach { $0.clearLegacyRatingTrend() }
            try modelContext.saveAndNotifyCloudBackup()
            didClearLegacyRatingTrend = true
        } catch {
            return
        }
    }

    private func refreshAllMetadata() {
        startRefresh(showNotice: true)
    }

    private func startRefresh(showNotice: Bool) {
        guard !isRefreshingAll, refreshTask == nil else { return }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-refresh") {
            isRefreshingAll = true
            isStoppingRefresh = false
            refreshProgress = BatchRefreshProgress(total: series.count)
            refreshTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                isRefreshingAll = false
                isStoppingRefresh = false
                refreshTask = nil
            }
            return
        }
        refreshTask = Task { @MainActor in
            await refreshAllMetadata(showNotice: showNotice)
            refreshTask = nil
        }
    }

    private func cancelRefresh() {
        isStoppingRefresh = true
        refreshTask?.cancel()
    }

    @MainActor
    private func refreshAllMetadata(showNotice: Bool) async {
        guard !isRefreshingAll else { return }
        let taskToCancel = refreshTask
        let backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "RedFruitTracker.BatchRefresh") {
            taskToCancel?.cancel()
        }
        defer {
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
            }
        }
        isRefreshingAll = true
        isStoppingRefresh = false
        defer { isRefreshingAll = false; isStoppingRefresh = false }

        let candidates = series.compactMap { item -> (SeriesRecord, URL)? in
            guard let sourceURL = item.sourceURL,
                  let url = URL(string: sourceURL),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return (item, url)
        }
        refreshProgress = BatchRefreshProgress(total: candidates.count)
        let skipped = series.count - candidates.count

        for (item, _) in candidates {
            if Task.isCancelled { break }
            do {
                _ = try await MetadataRefreshService.refresh(item, in: modelContext)
                refreshProgress.record(success: true)
            } catch {
                if Task.isCancelled { break }
                refreshProgress.record(success: false)
            }
        }

        if showNotice {
            let status = Task.isCancelled ? "已停止更新" : "更新完成"
            refreshNotice = "\(status)：已处理 \(refreshProgress.completed)/\(refreshProgress.total) 部，成功 \(refreshProgress.succeeded) 部，失败 \(refreshProgress.failed) 部。"
                + (skipped > 0 ? "另有 \(skipped) 部没有网页链接，已跳过。" : "")
                + "个人评分、点评、观看状态和书架顺序均保留。"
        }
        RecentSeriesWidgetSnapshot.refresh(series: series)
        BackgroundMetadataRefresh.scheduleNextRun()
    }
}

private struct LibraryHeader: View {
    @AppStorage("redFruitTracker.lastFileBackupTimestamp") private var lastBackupTimestamp = 0.0
    @AppStorage("redFruitTracker.backgroundRefreshInProgress") private var backgroundRefreshInProgress = false
    @AppStorage("redFruitTracker.backgroundRefreshProgress") private var backgroundRefreshProgress = ""
    @AppStorage("redFruitTracker.backgroundRefreshTotal") private var backgroundRefreshTotal = 0
    @AppStorage("redFruitTracker.backgroundRefreshCompleted") private var backgroundRefreshCompleted = 0
    @AppStorage("redFruitTracker.automaticFileBackupStatus") private var automaticBackupStatus = "尚未设置备份目录"
    @Binding var searchText: String
    let isRefreshing: Bool
    let progress: BatchRefreshProgress
    let isStopping: Bool
    let onCancel: () -> Void
    let onRefreshAll: () -> Void
    let onExportBackup: () -> Void
    let onImportBackup: () -> Void
    let onBackupSettings: (BackupDestination) -> Void
    let onOpenSearch: () -> Void
    @Binding var selectedTags: Set<String>

    private var lastBackupText: String {
        guard lastBackupTimestamp > 0 else { return "尚无备份" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM.dd  HH.mm"
        return "上次备份 \(formatter.string(from: Date(timeIntervalSince1970: lastBackupTimestamp)))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("漫剧记录")
                    .font(.system(size: 34, weight: .bold))
                    .accessibilityIdentifier("library-header-title")
                Spacer()
                Menu {
                    Button {
                        onBackupSettings(.automatic)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("自动备份设置")
                                Text(automaticBackupStatus)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "icloud.and.arrow.up")
                        }
                    }
                    Button(action: onExportBackup) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("导出备份到文件")
                                Text(lastBackupText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    Button {
                        onBackupSettings(.manual)
                    } label: {
                        Label("手动备份设置", systemImage: "gearshape")
                    }
                    Button(action: onImportBackup) {
                        Label("从文件恢复", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "externaldrive")
                        .font(.system(size: 24, weight: .medium))
                }
                .frame(width: 62, height: 62)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("file-backup-menu")
                .accessibilityLabel("文件备份与恢复")

                Button(action: onRefreshAll) {
                    if isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 24, weight: .medium))
                    }
                }
                .frame(width: 62, height: 62)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("library-refresh-button")
                .accessibilityLabel("重新读取全部公开资料")
                .disabled(isRefreshing)
            }

            if isRefreshing {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("已处理 \(progress.completed)/\(progress.total) 部")
                            .monospacedDigit()
                        Spacer()
                        Button(isStopping ? "正在停止…" : "停止", action: onCancel)
                            .accessibilityIdentifier("library-refresh-cancel")
                            .disabled(isStopping)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                        .accessibilityLabel("公开资料更新进度")
                        .accessibilityIdentifier("library-refresh-progress")
                    Text("成功 \(progress.succeeded) · 失败 \(progress.failed)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)

            }

            if !backgroundRefreshProgress.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        backgroundRefreshInProgress ? "后台资料更新中" : "后台资料更新",
                        systemImage: backgroundRefreshInProgress ? "arrow.triangle.2.circlepath" : "clock.arrow.circlepath"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                    if backgroundRefreshInProgress {
                        ProgressView(
                            value: Double(backgroundRefreshCompleted),
                            total: Double(max(backgroundRefreshTotal, 1))
                        )
                        .accessibilityIdentifier("background-refresh-progress")
                    }

                    Text(backgroundRefreshProgress)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("background-refresh-status")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Button(action: onOpenSearch) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(searchText.isEmpty ? "搜索作品名、简介或标签" : searchText)
                            .foregroundStyle(searchText.isEmpty ? Color.secondary : Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("library-search-field")
                .accessibilityLabel("搜索作品名、简介或标签")

                if !searchText.isEmpty || !selectedTags.isEmpty {
                    Button {
                        searchText = ""
                        selectedTags.removeAll()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 36, height: 44)
                    .accessibilityLabel("清除搜索和标签筛选")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(Capsule())
        }
        .padding(.horizontal, AppLayout.pageInset)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .systemGroupedBackground))

    }
}

private struct LibraryEmptyState: View {
    let isSearching: Bool
    let onClipboardImport: () -> Void
    let onCustomAdd: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: isSearching ? "magnifyingglass" : "books.vertical")
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(.secondary)

            Text(isSearching ? "没有匹配的作品" : "还没有记录")
                .font(.title3.weight(.semibold))

            Text(isSearching ? "换一个关键词试试" : "从红果漫剧分享一条链接，或手动添加作品")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if !isSearching {
                Label("检测剪贴板", systemImage: "doc.on.clipboard")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(Color.accentColor, in: Capsule())
                    .contentShape(Capsule())
                    .gesture(
                        LongPressGesture(minimumDuration: 0.35, maximumDistance: 20)
                            .exclusively(before: TapGesture())
                            .onEnded { gesture in
                                switch gesture {
                                case .first(true):
                                    onCustomAdd()
                                case .second:
                                    onClipboardImport()
                                default:
                                    break
                                }
                            }
                    )
                    .accessibilityElement()
                    .accessibilityLabel("检测剪贴板")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("empty-add-series-button")
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: 320)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

private struct ShareImportBanner: View {
    let url: URL
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square.fill")
                VStack(alignment: .leading, spacing: 2) {
                    Text("有一条待处理的分享链接")
                        .font(.subheadline.weight(.semibold))
                    Text(url.host ?? url.absoluteString)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, AppLayout.pageInset)
            .padding(.vertical, 10)
            .background(.thinMaterial)
        }
        .buttonStyle(.plain)
    }
}

private struct SeriesCard: View {
    let series: SeriesRecord
    let seasons: [SeasonRecord]
    let personal: PersonalRecord?
    let accessibilityIdentifier: String
    let onSelect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSelect) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack(alignment: .topTrailing) {
                        CoverView(urlString: series.coverURL, title: series.title)
                            .frame(width: 92, height: 128)
                            .accessibilityIdentifier("series-card-cover")
                            .accessibilityLabel("\(series.title)封面")
                        if series.isSerializing && completionStatus != .completed {
                            SerialStatusBadge()
                                .padding(5)
                        }
                    }
                    .fixedSize()

                    VStack(alignment: .leading, spacing: 8) {
                        Text(series.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                            .accessibilityIdentifier("series-card-title")

                        FixedWorkMetricGrid(metrics: [
                            WorkMetric(
                                id: "series-card-official-rating",
                                label: "官方",
                                value: series.officialRating.map { String(format: "%.1f", $0) } ?? "暂无评分",
                                tint: .orange,
                                symbol: "star.fill"
                            ),
                            WorkMetric(
                                id: "series-card-personal-rating",
                                label: "我的",
                                value: personal?.myRating.map { String(format: "%.1f", $0) } ?? "未评分",
                                tint: .blue,
                                symbol: "person.fill"
                            ),
                            WorkMetric(
                                id: "series-card-heat",
                                label: "热度",
                                value: compactHeatText,
                                tint: .pink,
                                symbol: "flame.fill"
                            ),
                            WorkMetric(
                                id: "series-card-season-count",
                                label: "季数",
                                    value: "\(series.manualSeasonCount ?? seasons.count)季",
                                tint: .teal,
                                symbol: "square.stack.3d.up.fill"
                            )
                        ])

                        TagFlowLayout(horizontalSpacing: 4, verticalSpacing: 4) {
                            CompactInfoPill(
                                text: completionStatusText,
                                systemImage: completionStatusSymbol,
                                tint: completionStatusTint
                            )
                            .accessibilityIdentifier("series-card-completion-status")

                            CompactInfoPill(
                                text: shelfState.title,
                                systemImage: shelfState.systemImage,
                                tint: shelfStateTint
                            )
                            .accessibilityIdentifier("series-card-shelf-state")

                            if personal?.followsUpdates == true {
                                CompactInfoPill(
                                    text: "追更",
                                    systemImage: "bell.badge.fill",
                                    tint: .indigo
                                )
                                .accessibilityIdentifier("series-card-follow-updates")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        TagFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            if tags.isEmpty {
                                TagPill(text: "标签待读取")
                            } else {
                                ForEach(tags, id: \.self) { tag in
                                    TagPill(text: tag)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: 52, alignment: .topLeading)
                        .clipped()
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                    .layoutPriority(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(accessibilityIdentifier)

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var tags: [String] {
        tagValues(series.tagsText)
    }

    private var compactHeatText: String {
        guard let heat = series.officialHeatText?.trimmingCharacters(in: .whitespacesAndNewlines), !heat.isEmpty else {
            return "待读取"
        }
        return heat.replacingOccurrences(of: "热度", with: "")
    }

    private var completionStatus: SeriesCompletionStatus {
        SeriesCompletionStatus(rawValue: series.completionStatus ?? "") ?? .unknown
    }

    private var completionStatusText: String {
        completionStatus.title
    }

    private var completionStatusSymbol: String {
        switch completionStatus {
        case .completed: return "checkmark.seal.fill"
        case .ongoing: return "clock"
        case .unknown: return "questionmark.circle"
        }
    }

    private var completionStatusTint: Color {
        switch completionStatus {
        case .completed: return .green
        case .ongoing: return .orange
        case .unknown: return .secondary
        }
    }

    private var shelfState: ShelfState {
        ShelfState.resolve(personal?.localShelfState)
    }

    private var shelfStateTint: Color {
        switch shelfState {
        case .unstarted: return .secondary
        case .watching: return .blue
        case .finished: return .green
        case .paused: return .orange
        case .dropped: return .red
        }
    }
}

private struct CompactInfoPill: View {
    let text: String
    let systemImage: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
            Text(text)
        }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(tint.opacity(0.1))
            .clipShape(Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(text)
    }
}

struct TagPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.65))
            .clipShape(Capsule())
    }
}

struct TagFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var rowCount = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let nextWidth = rowWidth == 0 ? size.width : rowWidth + horizontalSpacing + size.width
            if rowWidth > 0, nextWidth > maxWidth {
                totalHeight += rowHeight
                rowCount += 1
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = nextWidth
                rowHeight = max(rowHeight, size.height)
            }
        }

        if rowWidth > 0 {
            totalHeight += rowHeight
            rowCount += 1
        }

        return CGSize(
            width: proposal.width ?? min(maxWidth, rowWidth),
            height: totalHeight + CGFloat(max(0, rowCount - 1)) * verticalSpacing
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }

            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private final class CoverImageLoader: ObservableObject {
    private static let cache = NSCache<NSString, UIImage>()

    @Published private(set) var image: UIImage?
    @Published private(set) var isLoading = false
    @Published private(set) var hasFailed = false
    private var task: URLSessionDataTask?
    private var diskReadTask: Task<Void, Never>?
    private var loadedURL: String?

    func load(urlString: String?, force: Bool = false) {
        guard let normalizedURLString = CoverDiskCache.key(for: urlString),
              let url = URL(string: normalizedURLString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            task?.cancel()
            task = nil
            diskReadTask?.cancel()
            diskReadTask = nil
            loadedURL = nil
            image = nil
            isLoading = false
            hasFailed = false
            return
        }

        if !force, loadedURL == normalizedURLString, image != nil || isLoading { return }
        loadedURL = normalizedURLString
        task?.cancel()
        diskReadTask?.cancel()
        diskReadTask = nil
        hasFailed = false

        if let cached = Self.cache.object(forKey: normalizedURLString as NSString) {
            image = cached
            isLoading = false
            return
        }

        image = nil
        isLoading = true
        guard !force else {
            loadFromNetwork(url, cacheKey: normalizedURLString)
            return
        }

        diskReadTask = Task.detached(priority: .utility) { [weak self] in
            let cachedImage = CoverDiskCache.data(for: normalizedURLString).flatMap(Self.decodeImage)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.loadedURL == normalizedURLString else { return }
                self.diskReadTask = nil
                if let cachedImage {
                    Self.cache.setObject(cachedImage, forKey: normalizedURLString as NSString)
                    self.image = cachedImage
                    self.isLoading = false
                } else {
                    self.loadFromNetwork(url, cacheKey: normalizedURLString)
                }
            }
        }
    }

    private func loadFromNetwork(_ url: URL, cacheKey: String) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("image/jpeg,image/png,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("https://hongguoduanju.com/", forHTTPHeaderField: "Referer")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")

        task = URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            guard let data,
                  let httpResponse = response as? HTTPURLResponse,
                  200..<400 ~= httpResponse.statusCode,
                  let image = Self.decodeImage(data) else {
                DispatchQueue.main.async {
                    guard let self, self.loadedURL == cacheKey else { return }
                    self.image = nil
                    self.isLoading = false
                    self.hasFailed = true
                }
                return
            }

            Self.cache.setObject(image, forKey: cacheKey as NSString)
            CoverDiskCache.save(data, for: cacheKey)
            DispatchQueue.main.async {
                guard let self, self.loadedURL == cacheKey else { return }
                self.image = image
                self.isLoading = false
            }
        }
        task?.resume()
    }

    func retry() {
        load(urlString: loadedURL, force: true)
    }

    private static func decodeImage(_ data: Data) -> UIImage? {
        if let image = UIImage(data: data) {
            return image
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    deinit {
        task?.cancel()
        diskReadTask?.cancel()
    }
}

struct CoverView: View {
    @Environment(\.scenePhase) private var scenePhase

    let urlString: String?
    let title: String?

    let width: CGFloat
    let height: CGFloat
    @StateObject private var loader: CoverImageLoader

    init(urlString: String?, title: String? = nil, width: CGFloat = 92, height: CGFloat = 128) {
        self.urlString = urlString
        self.title = title
        self.width = width
        self.height = height
        _loader = StateObject(wrappedValue: CoverImageLoader())
    }

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemGroupedBackground)

            if let image = loader.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
            } else if loader.isLoading {
                ProgressView()
                    .tint(.secondary)
            } else if loader.hasFailed {
                Button(action: loader.retry) {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                        Text("重试封面")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(8)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cover-load-retry")
            } else {
                fallback
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.quaternary, lineWidth: 0.5)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear { loader.load(urlString: urlString) }
        .onChange(of: urlString) { _, newValue in loader.load(urlString: newValue) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, loader.hasFailed {
                loader.load(urlString: urlString)
            }
        }
    }

    private var fallback: some View {
        VStack(spacing: 8) {
            Image(systemName: "book.closed")
                .font(.system(size: 24, weight: .medium))
            if let title = title?.nilIfBlank {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 8)
            }
            if urlString?.nilIfBlank == nil {
                Text("暂无官方海报")
                    .font(.caption2)
            }
        }
        .foregroundStyle(.secondary)
    }
}

private struct StatsView: View {
    let onOpenSeries: (String) -> Void

    init(onOpenSeries: @escaping (String) -> Void) {
        self.onOpenSeries = onOpenSeries
    }

    @Query(sort: [
        SortDescriptor(\SeriesRecord.createdAt, order: .reverse),
        SortDescriptor(\SeriesRecord.sourceSeriesID)
    ])
    private var series: [SeriesRecord]
    @Query private var personalRecords: [PersonalRecord]
    @Query(filter: #Predicate<EpisodeRecord> { $0.isWatched })
    private var episodes: [EpisodeRecord]
    @Query(sort: \OfficialSnapshot.capturedAt, order: .reverse)
    private var snapshots: [OfficialSnapshot]
    @State private var tagStatisticsPeriod: TagStatisticsPeriod = .all
    @State private var selectedStatisticsYear = Calendar.current.component(.year, from: .now)
    @State private var tagStatisticsYearOptions = [Calendar.current.component(.year, from: .now)]
    @State private var tagStatisticsSummary = TagStatisticsSummary(workCount: 0, slices: [])
    @State private var isLoadingTagStatistics = true
    @State private var openPage: StatisticsPage?

    private enum StatisticsPage: Identifiable {
        case ranking
        case appointments
        case filter(LibraryFilter)

        var id: String {
            switch self {
            case .ranking: return "ranking"
            case .appointments: return "appointments"
            case .filter(let filter): return "filter-\(filter.rawValue)"
            }
        }
    }

    private var completedCount: Int {
        series.filter { $0.completionStatus == SeriesCompletionStatus.completed.rawValue }.count
    }

    private var ongoingCount: Int {
        series.filter { $0.completionStatus == SeriesCompletionStatus.ongoing.rawValue }.count
    }

    private var unknownStatusCount: Int {
        series.filter { $0.completionStatus == nil || $0.completionStatus == SeriesCompletionStatus.unknown.rawValue }.count
    }

    private var lastUpdateText: String {
        guard let date = snapshots.map(\.capturedAt).max() else { return "暂无更新" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var tagStatisticsSelection: Binding<TagStatisticsPeriod> {
        Binding(
            get: {
                if case .year(_) = tagStatisticsPeriod {
                    return .year(selectedStatisticsYear)
                }
                return tagStatisticsPeriod
            },
            set: { value in
                if case .year(_) = value {
                    tagStatisticsPeriod = .year(selectedStatisticsYear)
                } else {
                    tagStatisticsPeriod = value
                }
            }
        )
    }

    private func tagStatisticsSection(
        summary: TagStatisticsSummary,
        yearOptions: [Int],
        isLoading: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                openPage = .ranking
            } label: {
                HStack {
                    Text("观看类型")
                        .font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: AppLayout.minimumControlHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tag-statistics-ranking-link")
            .accessibilityHint("打开所有观看类型的排行")

            tagStatisticsControls(yearOptions: yearOptions)

            Button {
                openPage = .ranking
            } label: {
                ZStack {
                    Color.clear
                    Group {
                        if isLoading || summary.slices.isEmpty {
                            tagDistributionStatus(isLoading: isLoading)
                        } else {
                            tagDistributionOverview(summary: summary)
                        }
                    }
                    .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看观看类型排行")
            .accessibilityIdentifier("tag-statistics-overview-link")
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func tagStatisticsControls(yearOptions: [Int]) -> some View {
        HStack(spacing: 8) {
            Picker("统计周期", selection: tagStatisticsSelection) {
                Text("全部").tag(TagStatisticsPeriod.all)
                Text("本月").tag(TagStatisticsPeriod.month)
                Text("按年").tag(TagStatisticsPeriod.year(selectedStatisticsYear))
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("tag-statistics-period")

            Menu {
                ForEach(yearOptions, id: \.self) { year in
                    Button {
                        selectedStatisticsYear = year
                        tagStatisticsPeriod = .year(year)
                    } label: {
                        Text(verbatim: "\(year)年")
                    }
                    .accessibilityIdentifier("tag-statistics-year-\(year)")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.down")
                    Text(verbatim: "\(selectedStatisticsYear)年")
                }
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .accessibilityIdentifier("tag-statistics-year-menu")
            .accessibilityLabel("统计年份")
            .accessibilityValue("\(selectedStatisticsYear)年")
        }
    }

    private func tagDistributionStatus(isLoading: Bool) -> some View {
        HStack(spacing: 16) {
            distributionPlaceholder
            if isLoading {
                ProgressView()
            }
            Text(isLoading ? "正在整理观看类型" : "当前周期暂无作品")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
    }

    private func tagDistributionOverview(summary: TagStatisticsSummary) -> some View {
        let leading = Array(summary.slices.prefix(5))
        let proportions = leading.map(\.proportion)
        let remaining = summary.slices.dropFirst(leading.count).reduce(0) { $0 + $1.proportion }
        let peak = proportions.first ?? 1

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                TagDistributionDonut(workCount: summary.workCount, proportions: proportions, remaining: remaining)
                tagDistributionBars(leading, peak: peak)
                    .frame(minWidth: 116)
            }
            VStack(spacing: 12) {
                TagDistributionDonut(workCount: summary.workCount, proportions: proportions, remaining: remaining)
                tagDistributionBars(leading, peak: peak)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func tagDistributionBars(_ slices: [TagStatisticsSlice], peak: Double) -> some View {
        VStack(spacing: 8) {
            ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                TagStatisticsBarRow(slice: slice, peak: peak, index: index, compact: true)
                    .accessibilityIdentifier("tag-distribution-row-\(slice.tag)")
            }
        }
    }

    private var distributionPlaceholder: some View {
        Circle()
            .stroke(Color.secondary.opacity(0.18), lineWidth: 12)
            .frame(width: 96, height: 96)
    }

    var body: some View {
        let request = TagStatisticsRequest(
            input: TagStatistics.input(
                series: series,
                episodes: episodes,
                personalRecords: personalRecords
            ),
            period: tagStatisticsPeriod
        )
        let yearOptions = tagStatisticsYearOptions

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    tagStatisticsSection(
                        summary: tagStatisticsSummary,
                        yearOptions: yearOptions,
                        isLoading: isLoadingTagStatistics
                    )

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(LibraryFilter.allCases.filter { $0 != .all }) { filter in
                            Button {
                                openPage = filter == .appointments ? .appointments : .filter(filter)
                            } label: {
                                StatTile(
                                    title: filter.title,
                                    value: "\(count(for: filter))",
                                    symbol: filter.systemImage
                                )
                                .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("stats-filter-\(filter.rawValue)")
                        }
                    }

                    NavigationLink {
                        SeasonChangeLogView(series: series, snapshots: snapshots)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("季集数变化记录")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("查看哪部作品发生变化、旧值、新值和时间")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text("\(SeasonChangeHistory.changes(from: snapshots).count)")
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(AppLayout.pageInset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("season-change-log-link")

                    VStack(alignment: .leading, spacing: 10) {
                        Label("公开资料更新", systemImage: "arrow.clockwise")
                            .font(.headline)
                        Text("最近一次公开资料更新：\(lastUpdateText)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AppLayout.pageInset)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if unknownStatusCount > 0 {
                        Text("还有 \(unknownStatusCount) 部作品待手动选择完结状态。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    }
                    .padding(AppLayout.pageInset)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .fullScreenCover(item: $openPage) { page in
            switch page {
            case .ranking:
                NavigationStack {
                    TagStatisticsRankingView(
                        summary: tagStatisticsSummary,
                        periodTitle: tagStatisticsPeriod == .year(selectedStatisticsYear)
                            ? "\(selectedStatisticsYear)年"
                            : tagStatisticsPeriod.title,
                        isLoading: isLoadingTagStatistics
                    )
                }
            case .filter(let filter):
                NavigationStack {
                    FilteredSeriesView(filter: filter)
                }
            case .appointments:
                UpdateNotificationListView(initialSegment: 1, onOpenSeries: onOpenSeries)
            }
        }
        .task(id: request) {
            isLoadingTagStatistics = true
            let now = Date()
            let calendar = Calendar.current
            let result = await Task.detached(priority: .userInitiated) {
                let summary = TagStatistics.summary(
                    input: request.input,
                    period: request.period,
                    now: now,
                    calendar: calendar
                )
                let years = TagStatistics.yearOptions(
                    in: request.input,
                    currentYear: calendar.component(.year, from: now),
                    calendar: calendar
                )
                return (summary, years)
            }.value
            guard !Task.isCancelled else { return }
            tagStatisticsSummary = result.0
            tagStatisticsYearOptions = result.1
            isLoadingTagStatistics = false
        }
    }

}

private struct TagDistributionDonut: View {
    let workCount: Int
    let proportions: [Double]
    let remaining: Double

    var body: some View {
        ZStack {
            Chart {
                ForEach(proportions.indices, id: \.self) { index in
                    sector(for: proportions[index])
                        .foregroundStyle(TagStatisticsBarRow.color(at: index))
                }
                if remaining > 0 {
                    sector(for: remaining)
                        .foregroundStyle(Color.secondary.opacity(0.18))
                }
            }
            .chartLegend(.hidden)
            .allowsHitTesting(false)
            .accessibilityIdentifier("tag-distribution-chart")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("观看类型标签分布")

            VStack(spacing: 1) {
                Text("\(workCount)")
                    .font(.headline.monospacedDigit())
                    .accessibilityIdentifier("tag-distribution-work-count")
                Text("部")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .allowsHitTesting(false)
        }
        .frame(width: 112, height: 112)
    }

    private func sector(for proportion: Double) -> SectorMark {
        SectorMark(
            angle: .value("占比", proportion),
            innerRadius: .ratio(0.62),
            outerRadius: .ratio(0.96),
            angularInset: 1.5
        )
    }
}

private struct TagStatisticsRankingView: View {
    @Environment(\.dismiss) private var dismiss

    let summary: TagStatisticsSummary
    let periodTitle: String
    let isLoading: Bool

    var body: some View {
        Group {
            if isLoading {
                ProgressView("正在整理观看类型")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if summary.slices.isEmpty {
                ContentUnavailableView(
                    "暂无观看类型",
                    systemImage: "chart.bar.xaxis",
                    description: Text("当前统计周期还没有可用的作品标签。")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(periodTitle) · 共 \(summary.workCount) 部作品")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        LazyVStack(spacing: 8) {
                            ForEach(Array(summary.slices.enumerated()), id: \.element.id) { index, slice in
                                Button {
                                    dismiss()
                                    NotificationCenter.default.post(name: .searchLibraryTag, object: slice.tag)
                                } label: {
                                    TagStatisticsBarRow(
                                        slice: slice,
                                        peak: summary.slices.first?.proportion ?? 1,
                                        index: index,
                                        compact: false
                                    )
                                    .frame(minHeight: AppLayout.minimumControlHeight)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("tag-ranking-\(slice.tag)")
                                .accessibilityHint("在书架搜索此标签")
                            }
                        }
                        .padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                }
                .padding(AppLayout.pageInset)
            }
        }
    }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("观看类型排行")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("返回") { dismiss() }
            }
        }
    }
}

private struct TagStatisticsBarRow: View {
    let slice: TagStatisticsSlice
    let peak: Double
    let index: Int
    let compact: Bool

    private static let palette: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .indigo, .cyan]

    static func color(at index: Int) -> Color {
        palette[index % palette.count]
    }

    var body: some View {
        let color = Self.color(at: index)
        let barFraction = peak > 0 ? min(slice.proportion / peak, 1) : 0

        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(slice.tag)
                    .font(compact ? .caption : .subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(slice.proportion, format: .percent.precision(.fractionLength(1...(compact ? 1 : 2))))
                    .font(compact ? .caption.monospacedDigit() : .subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(color.opacity(0.1))
                    Capsule()
                        .fill(color)
                        .frame(width: proxy.size.width * barFraction)
                }
            }
            .frame(height: compact ? 5 : 9)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct UpdateNotificationListView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let onOpenSeries: (String) -> Void

    @Query(sort: \UpdateNotificationRecord.scheduledAt, order: .reverse)
    private var notifications: [UpdateNotificationRecord]
    @Query private var series: [SeriesRecord]
    @Query private var seasons: [SeasonRecord]
    @State private var selectedSegment = 0
    @State private var selectedIDs = Set<String>()
    @State private var editMode: EditMode = .inactive

    init(initialSegment: Int = 0, onOpenSeries: @escaping (String) -> Void) {
        _selectedSegment = State(initialValue: initialSegment)
        self.onOpenSeries = onOpenSeries
    }

    private var liveNotifications: [UpdateNotificationRecord] {
        notifications.filter { $0.scheduledAt <= .now }.sorted { $0.scheduledAt > $1.scheduledAt }
    }

    private var pendingNotifications: [UpdateNotificationRecord] {
        notifications.filter { $0.scheduledAt > .now }.sorted { $0.scheduledAt < $1.scheduledAt }
    }

    private var visibleNotifications: [UpdateNotificationRecord] {
        selectedSegment == 0 ? liveNotifications : pendingNotifications
    }

    private var selectedVisibleNotifications: [UpdateNotificationRecord] {
        visibleNotifications.filter { selectedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("更新提醒", selection: $selectedSegment) {
                    Text("已上线·\(liveNotifications.count)").tag(0)
                    Text("待上线·\(pendingNotifications.count)").tag(1)
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(height: 32)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .accessibilityIdentifier("update-notification-segment")
                notificationContent
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .toolbar(.visible, for: .navigationBar)
            .navigationTitle("我的预约")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(editMode == .active ? "完成" : "编辑") {
                        withAnimation {
                            editMode = editMode == .active ? .inactive : .active
                            selectedIDs.removeAll()
                        }
                    }
                    .accessibilityIdentifier("update-notification-edit")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .environment(\.editMode, $editMode)
            .onChange(of: selectedSegment) { _, _ in selectedIDs.removeAll() }
            .toolbar {
                if editMode == .active, !selectedIDs.isEmpty {
                    ToolbarItemGroup(placement: .bottomBar) {
                        if selectedSegment == 0 {
                            Button("已读") { markSelectedAsRead() }
                        }
                        Spacer()
                        Button("删除", role: .destructive) { deleteSelected() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var notificationContent: some View {
        if notifications.isEmpty {
            ContentUnavailableView(
                "暂无提醒",
                systemImage: "bell.slash",
                description: Text("为作品设置预约日期后，提醒会显示在这里")
            )
        } else if visibleNotifications.isEmpty {
            ContentUnavailableView(
                selectedSegment == 0 ? "暂无已上线提醒" : "暂无待上线提醒",
                systemImage: selectedSegment == 0 ? "checkmark.bell" : "calendar.badge.clock",
                description: Text(selectedSegment == 0 ? "预约日期到了的作品会显示在这里" : "为作品设置预约日期后会显示在这里")
            )
        } else {
            List {
                ForEach(visibleNotifications) { item in
                    notificationRow(item)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .animation(.default, value: visibleNotifications.map(\.id))
        }
    }

    private func notificationRow(_ item: UpdateNotificationRecord) -> some View {
        let work = series.first { $0.sourceSeriesID == item.sourceSeriesID }
        return Button {
            if editMode == .active {
                if selectedIDs.contains(item.id) {
                    selectedIDs.remove(item.id)
                } else {
                    selectedIDs.insert(item.id)
                }
            } else {
                if selectedSegment == 0 {
                    markAsRead(item)
                    try? modelContext.saveAndNotifyCloudBackup()
                }
                onOpenSeries(item.sourceSeriesID)
                dismiss()
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                CoverView(urlString: work?.coverURL, title: item.title, width: 66, height: 98)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text("第\(nextSeasonNumber(for: item))季")
                        Text("·")
                        Text(item.isDateUnknown == true ? "即将上线" : AppDateText.monthDay(item.scheduledAt))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(notificationTags(for: work))
                        if let heat = work?.officialHeatText?.trimmingCharacters(in: .whitespacesAndNewlines), !heat.isEmpty {
                            Text("·")
                            Text(heat.replacingOccurrences(of: "热度", with: ""))
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    if let intro = work?.intro.trimmingCharacters(in: .whitespacesAndNewlines), !intro.isEmpty {
                        Text(intro)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 98, maxHeight: 98, alignment: .topLeading)

                if editMode == .active {
                    ZStack {
                        Image(systemName: selectedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedIDs.contains(item.id) ? Color.accentColor : Color.secondary)
                            .font(.title3)
                            .frame(width: 28, height: 28)
                    }
                    .frame(width: 28, height: 98, alignment: .center)
                }
            }
            .frame(minHeight: 98, maxHeight: 98, alignment: .top)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.black.opacity(0.04), lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if selectedSegment == 0 {
                Button {
                    markAsRead(item)
                    try? modelContext.saveAndNotifyCloudBackup()
                } label: {
                    Label("已读", systemImage: "checkmark")
                }
                .tint(.blue)
            }

            Button(role: .destructive) {
                deleteAppointment(for: item)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private func notificationTags(for work: SeriesRecord?) -> String {
        guard let work else { return "" }
        return tagValues(work.tagsText).prefix(2).joined(separator: " · ")
    }

    private func markSelectedAsRead() {
        selectedVisibleNotifications.forEach(markAsRead)
        try? modelContext.saveAndNotifyCloudBackup()
        selectedIDs.removeAll()
    }

    private func deleteSelected() {
        selectedVisibleNotifications.forEach(deleteAppointment)
        selectedIDs.removeAll()
    }

    private func deleteAppointment(for item: UpdateNotificationRecord) {
        if item.scheduledAt <= .now {
            advanceSeasonCount(for: item)
        }
        let sourceID = item.sourceSeriesID
        let descriptor = FetchDescriptor<PersonalRecord>(
            predicate: #Predicate<PersonalRecord> { $0.sourceSeriesID == sourceID }
        )
        if let personal = (try? modelContext.fetch(descriptor))?.first {
            personal.nextSeasonDate = nil
            personal.nextSeasonDateUnknown = false
            personal.updatedAt = .now
        }
        UpdateNotificationService.cancelAppointment(seriesID: sourceID)
        modelContext.delete(item)
        try? modelContext.saveAndNotifyCloudBackup()
    }

    private func markAsRead(_ item: UpdateNotificationRecord) {
        if item.scheduledAt <= .now {
            advanceSeasonCount(for: item)
        }
        item.isRead = true
    }

    private func advanceSeasonCount(for notification: UpdateNotificationRecord) {
        guard !notification.isRead else { return }
        let sourceID = notification.sourceSeriesID
        guard let work = series.first(where: { $0.sourceSeriesID == sourceID }) else { return }
        let currentCount = work.manualSeasonCount ?? seasons
            .filter { $0.sourceSeriesID == sourceID }
            .map(\.seasonNumber)
            .max() ?? 0
        work.manualSeasonCount = max(currentCount, nextSeasonNumber(for: notification))
        work.updatedAt = .now
    }

    private func nextSeasonNumber(for notification: UpdateNotificationRecord) -> Int {
        let sourceID = notification.sourceSeriesID
        let seriesDescriptor = FetchDescriptor<SeriesRecord>(
            predicate: #Predicate<SeriesRecord> { $0.sourceSeriesID == sourceID }
        )
        if let count = (try? modelContext.fetch(seriesDescriptor))?.first?.manualSeasonCount {
            return count + 1
        }
        let descriptor = FetchDescriptor<SeasonRecord>(
            predicate: #Predicate<SeasonRecord> { season in
                season.sourceSeriesID == sourceID
            }
        )
        let seasons = (try? modelContext.fetch(descriptor)) ?? []
        return (seasons.map(\.seasonNumber).max() ?? 0) + 1
    }
}

private extension StatsView {
    func count(for filter: LibraryFilter) -> Int {
        switch filter {
        case .all:
            return series.count
        case .completed:
            return completedCount
        case .ongoing:
            return ongoingCount
        case .unknown:
            return unknownStatusCount
        case .appointments:
            return series.filter { item in
                personalRecords.first(where: { $0.sourceSeriesID == item.sourceSeriesID })?.nextSeasonDate != nil
            }.count
        case .followed:
            return series.filter { item in
                personalRecords.first(where: { $0.sourceSeriesID == item.sourceSeriesID })?.followsUpdates == true
            }.count
        case .serializing:
            return series.filter { item in
                item.isSerializing && item.completionStatus != SeriesCompletionStatus.completed.rawValue
            }.count
        case .unstarted, .watching, .finished, .paused, .dropped:
            return series.filter { item in
                ShelfState.resolve(
                    personalRecords.first(where: { $0.sourceSeriesID == item.sourceSeriesID })?.localShelfState
                ).rawValue == filter.rawValue
            }.count
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
            Text(value)
                .font(.title2.weight(.bold))
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct FilteredSeriesView: View {
    @Environment(\.dismiss) private var dismiss
    let filter: LibraryFilter

    @State private var selectedSeries: SeriesRecord?

    @Query(sort: [
        SortDescriptor(\SeriesRecord.createdAt, order: .reverse),
        SortDescriptor(\SeriesRecord.sourceSeriesID)
    ])
    private var series: [SeriesRecord]
    @Query(sort: \SeasonRecord.seasonNumber)
    private var seasons: [SeasonRecord]
    @Query private var personalRecords: [PersonalRecord]

    private var filteredSeries: [SeriesRecord] {
        series.filter { item in
            switch filter {
            case .all:
                return true
            case .completed:
                return item.completionStatus == SeriesCompletionStatus.completed.rawValue
            case .ongoing:
                return item.completionStatus == SeriesCompletionStatus.ongoing.rawValue
            case .unknown:
                return item.completionStatus == nil
                    || item.completionStatus == SeriesCompletionStatus.unknown.rawValue
            case .appointments:
                return personalRecords.first(where: { $0.sourceSeriesID == item.sourceSeriesID })?.nextSeasonDate != nil
            case .followed:
                return personalRecords.first(where: { $0.sourceSeriesID == item.sourceSeriesID })?.followsUpdates == true
            case .serializing:
                return item.isSerializing && item.completionStatus != SeriesCompletionStatus.completed.rawValue
            case .unstarted, .watching, .finished, .paused, .dropped:
                return ShelfState.resolve(
                    personalRecords.first(where: { $0.sourceSeriesID == item.sourceSeriesID })?.localShelfState
                ).rawValue == filter.rawValue
            }
        }
    }

    var body: some View {
        Group {
            if filteredSeries.isEmpty {
                ContentUnavailableView(
                    filter.title,
                    systemImage: filter.systemImage,
                    description: Text("暂时没有符合条件的作品")
                )
            } else {
                List(filteredSeries) { item in
                    SeriesCard(
                        series: item,
                        seasons: seasons.filter { $0.sourceSeriesID == item.sourceSeriesID },
                        personal: personalRecords.first { $0.sourceSeriesID == item.sourceSeriesID },
                        accessibilityIdentifier: "filtered-series-\(item.sourceSeriesID)",
                        onSelect: { selectedSeries = item }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle(filter.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
                    .accessibilityIdentifier("filtered-series-close")
            }
        }
        .navigationDestination(item: $selectedSeries) { item in
            SeriesDetailView(series: item)
        }
    }
}

private struct SeasonChangeLogView: View {
    let series: [SeriesRecord]
    let snapshots: [OfficialSnapshot]

    private var changes: [SeasonCountChange] {
        SeasonChangeHistory.changes(from: snapshots)
    }

    private var titles: [String: String] {
        Dictionary(uniqueKeysWithValues: series.map { ($0.sourceSeriesID, $0.title) })
    }

    var body: some View {
        Group {
            if changes.isEmpty {
                ContentUnavailableView(
                    "暂无变化记录",
                    systemImage: "arrow.triangle.2.circlepath",
                    description: Text("公开资料更新后，季数或集数发生变化时会记录在这里")
                )
            } else {
                List(changes) { change in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(titles[change.sourceSeriesID] ?? "未命名作品")
                            .font(.headline)
                        Text("季数：\(countText(change.previousSeasonCount)) → \(countText(change.currentSeasonCount))")
                            .font(.subheadline)
                        Text("集数：\(countText(change.previousEpisodeCount)) → \(countText(change.currentEpisodeCount))")
                            .font(.subheadline)
                        Text(change.capturedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("季集数变化")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func countText(_ value: Int?) -> String {
        value.map(String.init) ?? "未记录"
    }
}

struct AddSeriesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let initialURL: URL?
    let autoSaveInitialURL: Bool
    let relatedToSeriesID: String?
    let compactAutoImport: Bool
    let onCompactAutoImportProgress: (String, Double) -> Void
    let onCompactAutoImportFinished: (String) -> Void
    let onSaved: () -> Void

    @State private var sourceURLText: String
    @State private var detectedTitle: String
    @State private var coverURLText = ""
    @State private var tagsText = ""
    @State private var intro = ""
    @State private var officialRatingText = ""
    @State private var officialRatingCount: Int?
    @State private var officialHeatText = ""
    @State private var officialHeatScore: Double?
    @State private var originalTitle = ""
    @State private var originalCoverURL = ""
    @State private var originalURL = ""
    @State private var originalRating: Double?
    @State private var originalStatus = ""
    @State private var myRatingText = ""
    @State private var myReview = ""
    @State private var completionStatus = SeriesCompletionStatus.unknown.rawValue
    @State private var isSerializing = false
    @State private var onlineDate: Date?
    @State private var shelfState = "unstarted"
    @State private var followsUpdates = false
    @State private var nextSeasonDate: Date?
    @State private var nextSeasonDateUnknown = false
    @State private var includeFirstSeason = false
    @State private var firstSeasonNumber = 1
    @State private var firstSeasonEpisodeCount = 0
    @State private var isFetching = false
    @State private var notice: String?
    @State private var errorMessage: String?
    @State private var duplicateNotice: String?
    @State private var detectedSeasons: [PublicSeasonMetadata] = []
    @State private var coverCandidates: [String] = []
    @State private var lastFetchedURL: String?
    @State private var hasAutoSavedInitialURL = false
    @State private var didFetchPublicMetadata = false

    init(
        initialURL: URL?,
        autoSaveInitialURL: Bool = false,
        relatedToSeriesID: String? = nil,
        compactAutoImport: Bool = false,
        onCompactAutoImportProgress: @escaping (String, Double) -> Void = { _, _ in },
        onCompactAutoImportFinished: @escaping (String) -> Void = { _ in },
        onSaved: @escaping () -> Void
    ) {
        self.initialURL = initialURL
        self.autoSaveInitialURL = autoSaveInitialURL
        self.relatedToSeriesID = relatedToSeriesID
        self.compactAutoImport = compactAutoImport
        self.onCompactAutoImportProgress = onCompactAutoImportProgress
        self.onCompactAutoImportFinished = onCompactAutoImportFinished
        self.onSaved = onSaved
        _sourceURLText = State(initialValue: initialURL?.absoluteString ?? "")
        _detectedTitle = State(initialValue: initialURL.flatMap { TitleNormalizer.fallback(from: $0) } ?? "")
    }

    @ViewBuilder
    var body: some View {
        if compactAutoImport {
            Color.clear
                .frame(width: 1, height: 1)
                .task {
                    guard let initialURL else {
                        onCompactAutoImportFinished("没有识别到分享链接")
                        return
                    }
                    onCompactAutoImportProgress("正在解析分享链接…", 0.12)
                    fetchMetadata(for: initialURL, force: true)
                }
        } else {
            formBody
        }
    }

    private var formBody: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("红果分享链接", text: $sourceURLText, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .accessibilityIdentifier("add-series-source-url")

                    Button(action: fetchMetadata) {
                        HStack {
                            Label("读取公开资料", systemImage: "arrow.down.circle")
                            Spacer()
                            if isFetching {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isFetching || sourceURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if !detectedTitle.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("自动识别的作品", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(detectedTitle)
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Label("粘贴链接后自动读取名称", systemImage: "sparkles")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if !detectedSeasons.isEmpty {
                        Label("已识别 \(detectedSeasons.count) 季公开资料", systemImage: "square.stack.3d.up.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if let notice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("作品")
                } footer: {
                    Text("可以直接粘贴带说明文字的分享内容，应用会自动提取其中的网页链接。")
                }

                if !coverCandidates.isEmpty {
                    Section("候选封面") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(coverCandidates, id: \.self) { candidate in
                                    Button {
                                        coverURLText = candidate
                                    } label: {
                                        CoverView(urlString: candidate, width: 72, height: 104)
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(
                                                        candidate == coverURLText ? Color.accentColor : .clear,
                                                        lineWidth: 3
                                                    )
                                            }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(candidate == coverURLText ? "当前封面" : "选择候选封面")
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        Text(coverURLText.isEmpty
                             ? "没有足够把握自动选封面，请点选人物海报或主角海报。"
                             : "已优先选择官方主图；如果不合适，可以点选其他候选图。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("展示信息") {
                    TextField("封面图片链接（可选）", text: $coverURLText)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("标签，例如 修仙,爽剧", text: $tagsText)
                    TextField("简介", text: $intro, axis: .vertical)
                        .lineLimit(3...6)
                    if relatedToSeriesID != nil {
                        Label("保存后自动关联到当前作品的同 IP 作品", systemImage: "link")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("官方数据（可选）") {
                    TextField("官方评分", text: $officialRatingText)
                        .keyboardType(.decimalPad)
                    TextField("官方热度", text: $officialHeatText)
                }

                Section("我的记录") {
                    TextField("我的评分（0–10）", text: $myRatingText)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("add-personal-rating")

                    TextField("我的评价（可选）", text: $myReview, axis: .vertical)
                        .lineLimit(1...)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("add-personal-review")

                    Picker("完结状态", selection: $completionStatus) {
                        ForEach(SeriesCompletionStatus.allCases) { status in
                            Text(status.title).tag(status.rawValue)
                        }
                    }

                    Toggle("连载", isOn: $isSerializing)
                        .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)

                    Picker("书架状态", selection: $shelfState) {
                        Text("未开始").tag("unstarted")
                        Text("观看中").tag("watching")
                        Text("已看完").tag("finished")
                        Text("暂时搁置").tag("paused")
                        Text("弃剧").tag("dropped")
                    }

                    Toggle("追更", isOn: $followsUpdates)
                        .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)
                    OptionalDatePickerRow(
                        date: $nextSeasonDate,
                        identifier: "add-next-season-date-picker"
                    )
                    .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)
                    Toggle("即将上线", isOn: $nextSeasonDateUnknown)
                        .accessibilityIdentifier("add-next-season-date-unknown")
                        .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)

                    Toggle("手动添加季", isOn: $includeFirstSeason)
                        .accessibilityIdentifier("manual-season-toggle")
                        .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)
                    if includeFirstSeason {
                        Stepper("第\(firstSeasonNumber)季", value: $firstSeasonNumber, in: 1...99)
                            .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)
                        Stepper("预计 \(firstSeasonEpisodeCount) 集", value: $firstSeasonEpisodeCount, in: 0...999)
                            .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)
                    }
                }
            }
            .navigationTitle("添加作品")
            .onChange(of: completionStatus) { _, status in
                guard status == SeriesCompletionStatus.completed.rawValue else { return }
                followsUpdates = false
                isSerializing = false
                nextSeasonDate = nil
                nextSeasonDateUnknown = false
                includeFirstSeason = false
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .fontWeight(.semibold)
                }
            }
            .alert(duplicateNotice == nil ? "无法保存" : "作品已添加", isPresented: Binding(
                get: { errorMessage != nil || duplicateNotice != nil },
                set: {
                    if !$0 {
                        errorMessage = nil
                        duplicateNotice = nil
                    }
                }
            )) {
                Button("好", role: .cancel) {
                    if duplicateNotice != nil { dismiss() }
                    errorMessage = nil
                    duplicateNotice = nil
                }
            } message: {
                Text(duplicateNotice ?? errorMessage ?? "")
            }
            .onChange(of: sourceURLText) { _, newValue in
                handlePastedText(newValue)
            }
            .task {
                guard let initialURL else { return }
                fetchMetadata(for: initialURL, force: true)
            }
        }
    }

    private func fetchMetadata() {
        guard let url = URLExtractor.firstURL(in: sourceURLText) else {
            errorMessage = "请输入以 http:// 或 https:// 开头的分享链接。"
            return
        }
        fetchMetadata(for: url, force: true)
    }

    private func handlePastedText(_ value: String) {
        guard let url = URLExtractor.firstURL(in: value) else { return }
        let normalizedURL = url.absoluteString
        if value != normalizedURL {
            sourceURLText = normalizedURL
        }
        guard lastFetchedURL != normalizedURL else { return }
        fetchMetadata(for: url)
    }

    private func fetchMetadata(for url: URL, force: Bool = false) {
        let normalizedURL = url.absoluteString
        guard force || lastFetchedURL != normalizedURL || detectedTitle.isEmpty else { return }

        isFetching = true
        if compactAutoImport {
            onCompactAutoImportProgress("正在获取公开资料…", 0.20)
        }
        notice = nil
        errorMessage = nil
        lastFetchedURL = normalizedURL

        Task {
            do {
                let metadata = try await PublicMetadataService.shared.fetch(from: url)
                await MainActor.run {
                    guard lastFetchedURL == normalizedURL else { return }
                    detectedTitle = metadata.title ?? TitleNormalizer.fallback(from: url) ?? ""
                    if compactAutoImport {
                        onCompactAutoImportProgress("已获取名称，正在读取封面…", 0.42)
                    }
                    coverCandidates = metadata.coverCandidates
                    if coverURLText.isEmpty {
                        coverURLText = metadata.coverURL ?? ""
                    }
                    if intro.isEmpty { intro = metadata.intro ?? "" }
                    if tagsText.isEmpty { tagsText = metadata.tagsText ?? "" }
                    if officialRatingText.isEmpty, let rating = metadata.officialRating {
                        officialRatingText = String(format: "%.1f", rating)
                    }
                    officialRatingCount = metadata.officialRatingCount
                    if officialHeatText.isEmpty { officialHeatText = metadata.officialHeatText ?? "" }
                    officialHeatScore = metadata.officialHeatScore
                    originalTitle = metadata.originalTitle ?? ""
                    originalCoverURL = metadata.originalCoverURL ?? ""
                    originalURL = metadata.originalURL ?? ""
                    originalRating = metadata.originalRating
                    originalStatus = metadata.originalStatus ?? ""
                    if let status = metadata.completionStatus { completionStatus = status }
                    onlineDate = metadata.onlineDate
                    detectedSeasons = metadata.seasons
                    if compactAutoImport {
                        onCompactAutoImportProgress("已获取封面和基本信息，正在读取季集…", 0.72)
                    }
                    includeFirstSeason = false
                    let coverNotice = metadata.coverURL == nil && !metadata.coverCandidates.isEmpty
                        ? "未自动采用不确定的图片，请在候选封面中选择人物海报。"
                        : nil
                    let metadataNotice = metadata.seasons.isEmpty
                        ? "已读取公开资料，请核对后保存。"
                        : "已读取公开资料和 \(metadata.seasons.count) 季分集信息，请核对后保存。"
                    notice = [metadataNotice, coverNotice]
                        .compactMap { $0 }
                        .joined(separator: " ")
                    isFetching = false
                    autoSaveIfNeeded()
                }
            } catch {
                await MainActor.run {
                    guard lastFetchedURL == normalizedURL else { return }
                    detectedTitle = TitleNormalizer.fallback(from: url) ?? ""
                    detectedSeasons = []
                    includeFirstSeason = false
                    notice = "没有读到完整公开资料，可以保存链接后再补充。"
                    isFetching = false
                    if compactAutoImport {
                        onCompactAutoImportProgress("公开资料读取不完整，正在保存已读取内容…", 0.72)
                    }
                    autoSaveIfNeeded()
                }
            }
        }
    }

    private func autoSaveIfNeeded() {
        guard autoSaveInitialURL, !hasAutoSavedInitialURL else { return }
        hasAutoSavedInitialURL = true
        Task { @MainActor in
            save()
        }
    }

    private func save() {
        guard let sourceURL = URLExtractor.firstURL(in: sourceURLText) else {
            errorMessage = "请先粘贴有效的红果分享链接。"
            return
        }

        let identity = SeriesImportIdentity(title: detectedTitle, fallbackURL: sourceURL)
        let cleanTitle = identity.baseTitle.isEmpty ? "待补充作品" : identity.baseTitle
        let cleanURL = sourceURL.absoluteString
        let canScheduleNextSeason = completionStatus != SeriesCompletionStatus.completed.rawValue

        do {
            let record = try SeriesRecordLookup.existing(matching: identity, in: modelContext)
            if let record {
                record.createdAt = .now
                try modelContext.saveAndNotifyCloudBackup()
                RecentSeriesWidgetSnapshot.refresh(context: modelContext)
                onSaved()
                if compactAutoImport {
                    onCompactAutoImportProgress("资料已保存，正在整理书架…", 0.92)
                    onCompactAutoImportFinished("已添加到书架")
                }
                duplicateNotice = "这部作品已经添加过。本次只更新了添加时间，并移到了书架最前面。原有评分、评价和其他记录均未更改。"
                return
            }

            let normalizedRatingText = myRatingText.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: ".")
            let personalRating = normalizedRatingText.isEmpty ? nil : Double(normalizedRatingText)
            guard normalizedRatingText.isEmpty || personalRating.map({ (0...10).contains($0) }) == true else {
                errorMessage = "我的评分请输入 0 到 10 之间的数字。"
                return
            }

            let sourceID = record?.sourceSeriesID ?? identity.sourceID
            let target = record ?? SeriesRecord(
                sourceSeriesID: sourceID,
                title: cleanTitle,
                sourceURL: cleanURL.nilIfBlank
            )
            if record == nil {
                modelContext.insert(target)
            }

            if let relatedToSeriesID, sourceID != relatedToSeriesID {
                let relatedDescriptor = FetchDescriptor<SeriesRecord>(
                    predicate: #Predicate<SeriesRecord> { $0.sourceSeriesID == relatedToSeriesID }
                )
                if let relatedWork = try modelContext.fetch(relatedDescriptor).first {
                    let groupKey = RelatedIPGroup.key(
                        existingKey: relatedWork.relatedIPKey,
                        sourceSeriesID: relatedWork.sourceSeriesID
                    )
                    relatedWork.relatedIPKey = groupKey
                    relatedWork.updatedAt = .now
                    if let previousKey = target.relatedIPKey?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !previousKey.isEmpty,
                       previousKey != groupKey {
                        let previousGroupDescriptor = FetchDescriptor<SeriesRecord>(
                            predicate: #Predicate<SeriesRecord> { $0.relatedIPKey == previousKey }
                        )
                        for member in try modelContext.fetch(previousGroupDescriptor) {
                            member.relatedIPKey = groupKey
                            member.updatedAt = .now
                        }
                    }
                    target.relatedIPKey = groupKey
                }
            }

            target.sourceURL = SeriesLinkPolicy.primary(existing: target.sourceURL, incoming: cleanURL)
            target.title = cleanTitle
            if target.originalTitle == nil { target.originalTitle = originalTitle.nilIfBlank }
            if target.originalCoverURL == nil { target.originalCoverURL = originalCoverURL.nilIfBlank }
            if target.originalURL == nil { target.originalURL = originalURL.nilIfBlank }
            if target.originalRating == nil { target.originalRating = originalRating }
            if target.originalStatus == nil { target.originalStatus = originalStatus.nilIfBlank }
            if CoverURLSelector.shouldReplaceExisting(target.coverURL), let coverURL = coverURLText.nilIfBlank {
                target.coverURL = coverURL
            }
            if target.intro.isEmpty {
                target.intro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if target.tagsText.isEmpty {
                target.tagsText = tagsText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let rating = Double(officialRatingText) { target.officialRating = rating }
            if let officialRatingCount { target.officialRatingCount = officialRatingCount }
            if let officialHeatScore { target.officialHeatScore = officialHeatScore }
            if let heat = officialHeatText.nilIfBlank { target.officialHeatText = heat }
            if let onlineDate { target.onlineDate = onlineDate }
            if record == nil || completionStatus != SeriesCompletionStatus.unknown.rawValue {
                target.completionStatus = completionStatus
            }
            target.isSerializing = canScheduleNextSeason && isSerializing
            target.updatedAt = .now

            var personalDescriptor = FetchDescriptor<PersonalRecord>(
                predicate: #Predicate<PersonalRecord> { $0.sourceSeriesID == sourceID }
            )
            personalDescriptor.fetchLimit = 1
            let personalRecords = try modelContext.fetch(personalDescriptor)
            if let personal = personalRecords.first(where: { $0.sourceSeriesID == sourceID }) {
                if record == nil {
                    personal.localShelfState = shelfState
                    personal.viewingStatusChangedAt = shelfState == ShelfState.unstarted.rawValue ? nil : .now
                    personal.followsUpdates = canScheduleNextSeason && followsUpdates
                    personal.followedAt = personal.followsUpdates ? .now : nil
                    personal.nextSeasonDate = canScheduleNextSeason ? nextSeasonDate : nil
                    personal.nextSeasonDateUnknown = canScheduleNextSeason && nextSeasonDateUnknown
                } else if canScheduleNextSeason, let nextSeasonDate {
                    personal.nextSeasonDate = nextSeasonDate
                    personal.nextSeasonDateUnknown = false
                } else if canScheduleNextSeason && nextSeasonDateUnknown {
                    personal.nextSeasonDate = nil
                    personal.nextSeasonDateUnknown = true
                } else if !canScheduleNextSeason {
                    personal.followsUpdates = false
                    personal.followedAt = nil
                    personal.nextSeasonDate = nil
                    personal.nextSeasonDateUnknown = false
                }
                if let personalRating { personal.myRating = RatingScale.normalized(personalRating) }
                if !myReview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    personal.review = myReview.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                personal.updatedAt = .now
            } else {
                let personal = PersonalRecord(sourceSeriesID: sourceID)
                personal.localShelfState = shelfState
                personal.viewingStatusChangedAt = shelfState == ShelfState.unstarted.rawValue ? nil : .now
                personal.followsUpdates = canScheduleNextSeason && followsUpdates
                personal.followedAt = personal.followsUpdates ? .now : nil
                personal.nextSeasonDate = canScheduleNextSeason ? nextSeasonDate : nil
                personal.nextSeasonDateUnknown = canScheduleNextSeason && nextSeasonDateUnknown
                personal.myRating = personalRating.map(RatingScale.normalized)
                personal.review = myReview.trimmingCharacters(in: .whitespacesAndNewlines)
                modelContext.insert(personal)
            }

            if !canScheduleNextSeason {
                let notificationDescriptor = FetchDescriptor<UpdateNotificationRecord>(
                    predicate: #Predicate<UpdateNotificationRecord> { $0.sourceSeriesID == sourceID }
                )
                if let existingNotification = try modelContext.fetch(notificationDescriptor).first {
                    modelContext.delete(existingNotification)
                }
                UpdateNotificationService.cancelAppointment(seriesID: sourceID)
            } else if let nextSeasonDate {
                let notificationDescriptor = FetchDescriptor<UpdateNotificationRecord>(
                    predicate: #Predicate<UpdateNotificationRecord> { $0.sourceSeriesID == sourceID }
                )
                let existingNotification = try modelContext.fetch(notificationDescriptor).first
                let dateChanged = existingNotification.map {
                    !Calendar.current.isDate($0.scheduledAt, inSameDayAs: nextSeasonDate)
                } ?? true
                let notification = existingNotification ?? UpdateNotificationRecord(
                    sourceSeriesID: sourceID,
                    title: cleanTitle,
                    scheduledAt: nextSeasonDate
                )
                if existingNotification == nil { modelContext.insert(notification) }
                notification.title = cleanTitle
                notification.scheduledAt = nextSeasonDate
                notification.isDateUnknown = false
                if dateChanged { notification.isRead = false }
                Task {
                    await UpdateNotificationService.scheduleAppointment(
                        seriesID: sourceID,
                        title: cleanTitle,
                        date: nextSeasonDate
                    )
                }
            } else if canScheduleNextSeason && nextSeasonDateUnknown {
                let notificationDescriptor = FetchDescriptor<UpdateNotificationRecord>(
                    predicate: #Predicate<UpdateNotificationRecord> { $0.sourceSeriesID == sourceID }
                )
                let existingNotification = try modelContext.fetch(notificationDescriptor).first
                let notification = existingNotification ?? UpdateNotificationRecord(
                    sourceSeriesID: sourceID,
                    title: cleanTitle,
                    scheduledAt: .distantFuture,
                    isDateUnknown: true
                )
                if existingNotification == nil { modelContext.insert(notification) }
                notification.title = cleanTitle
                notification.scheduledAt = .distantFuture
                notification.isDateUnknown = true
                notification.isRead = false
                UpdateNotificationService.cancelAppointment(seriesID: sourceID)
            } else if record == nil {
                let notificationDescriptor = FetchDescriptor<UpdateNotificationRecord>(
                    predicate: #Predicate<UpdateNotificationRecord> { $0.sourceSeriesID == sourceID }
                )
                if let existingNotification = try modelContext.fetch(notificationDescriptor).first {
                    modelContext.delete(existingNotification)
                    UpdateNotificationService.cancelAppointment(seriesID: sourceID)
                }
            }

            let seasonDescriptor = FetchDescriptor<SeasonRecord>(
                predicate: #Predicate<SeasonRecord> { $0.sourceSeriesID == sourceID }
            )
            let episodeDescriptor = FetchDescriptor<EpisodeRecord>(
                predicate: #Predicate<EpisodeRecord> { $0.sourceSeriesID == sourceID }
            )
            let existingSeasons = try modelContext.fetch(seasonDescriptor)
            let existingEpisodes = try modelContext.fetch(episodeDescriptor)
            var importedSeasons = detectedSeasons

            if detectedSeasons.isEmpty, includeFirstSeason, canScheduleNextSeason {
                let fallbackSeasonNumber = identity.inferredSeasonNumber ?? firstSeasonNumber
                importedSeasons = [PublicSeasonMetadata(
                    seasonNumber: fallbackSeasonNumber,
                    title: "第\(fallbackSeasonNumber)季",
                    episodeCount: firstSeasonEpisodeCount,
                    sourceURL: cleanURL.nilIfBlank,
                    episodes: []
                )]
            }

            for metadataSeason in importedSeasons {
                let season = existingSeasons.first {
                    $0.sourceSeriesID == sourceID
                        && $0.seasonNumber == metadataSeason.seasonNumber
                } ?? SeasonRecord(
                    sourceSeriesID: sourceID,
                    seasonNumber: metadataSeason.seasonNumber
                )
                if !existingSeasons.contains(where: { $0 === season }) {
                    modelContext.insert(season)
                }

                season.title = metadataSeason.title ?? "第\(metadataSeason.seasonNumber)季"
                season.episodeCount = SeasonEpisodeCount.latest(
                    existing: season.episodeCount,
                    reported: metadataSeason.episodeCount,
                    observed: metadataSeason.episodes.count
                )
                season.sourceURL = metadataSeason.sourceURL ?? cleanURL.nilIfBlank ?? season.sourceURL
                season.updatedAt = .now

                for metadataEpisode in metadataSeason.episodes {
                    let episode = existingEpisodes.first {
                        $0.sourceSeriesID == sourceID
                            && $0.seasonNumber == metadataSeason.seasonNumber
                            && $0.episodeNumber == metadataEpisode.episodeNumber
                    } ?? EpisodeRecord(
                        sourceVid: "\(sourceID)#s\(metadataSeason.seasonNumber)#e\(metadataEpisode.episodeNumber)",
                        sourceSeriesID: sourceID,
                        seasonNumber: metadataSeason.seasonNumber,
                        episodeNumber: metadataEpisode.episodeNumber
                    )
                    if !existingEpisodes.contains(where: { $0 === episode }) {
                        modelContext.insert(episode)
                    }
                    if let title = metadataEpisode.title, !title.isEmpty { episode.title = title }
                    if let webURL = metadataEpisode.webURL { episode.webURL = webURL }
                }

            }

            if officialHeatScore != nil || officialHeatText.nilIfBlank != nil || !importedSeasons.isEmpty {
                let snapshot = OfficialSnapshot(sourceSeriesID: sourceID)
                snapshot.officialHeatScore = officialHeatScore
                snapshot.officialHeatText = officialHeatText.nilIfBlank
                if !importedSeasons.isEmpty {
                    snapshot.seasonCount = importedSeasons.count
                    snapshot.episodeCount = importedSeasons.map(\.episodeCount).reduce(0, +)
                }
                modelContext.insert(snapshot)
            }

            try modelContext.saveAndNotifyCloudBackup()
            RecentSeriesWidgetSnapshot.refresh(context: modelContext)
            onSaved()
            if compactAutoImport {
                onCompactAutoImportProgress("资料已保存，正在整理书架…", 0.92)
                onCompactAutoImportFinished("已添加到书架")
            }
            dismiss()
        } catch {
            if compactAutoImport {
                onCompactAutoImportFinished("自动添加失败：\(error.localizedDescription)")
            }
            errorMessage = error.localizedDescription
        }
    }
}

extension String {
    var nilIfBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
