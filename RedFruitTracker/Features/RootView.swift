import Foundation
import Foundation
import Charts
import ImageIO
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import UIKit

private struct ManualBackupFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.redFruitPortableBackup, .json] }

    private enum Source {
        case data(Data)
    }

    private let source: Source

    init(data: Data) {
        source = .data(data)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        source = .data(data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data: Data
        switch source {
        case .data(let contents):
            data = contents
        }
        return FileWrapper(regularFileWithContents: data)
    }
}

@ModelActor
actor LibraryBackupSnapshotActor {
    func export(exportedAt: Date = .now) throws -> LibraryBackupArchive {
        try LibraryBackupArchive.export(from: modelContext, exportedAt: exportedAt)
    }
}

extension Notification.Name {
    static let searchLibraryTag = Notification.Name("RedFruitTracker.searchLibraryTag")
    static let applyLibraryTagSearch = Notification.Name("RedFruitTracker.applyLibraryTagSearch")
}

extension View {
    func metadataRefreshAlert(_ report: MetadataRefreshReport?, isPresented: Binding<Bool>) -> some View {
        alert(report?.title ?? "更新结果", isPresented: isPresented, presenting: report) { report in
            if !report.errors.isEmpty {
                Button("复制错误") { UIPasteboard.general.string = report.copyText }
            }
            Button("确定", role: .cancel) {}
        } message: { report in
            Text(report.message)
        }
    }
}

struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    private let metadataRefresh = BackgroundMetadataRefresh.shared
    @AppStorage("redFruitTracker.lastFileBackupTimestamp") private var lastFileBackupTimestamp = 0.0
    @AppStorage(AutomaticFileBackupService.statusKey) private var automaticBackupStatus = "尚未设置备份目录"
    @AppStorage("redFruitTracker.automaticFileBackupFailureAcknowledged") private var acknowledgedAutomaticBackupFailure = ""

    @State private var selectedTab = 0
    @State private var isShowingCharacterRanking = false
    @State private var isShowingAdd = false
    @State private var isShowingPerformanceDiagnostics = false
    @State private var isShowingServerSync = false
    @State private var fileBackupFeedback: String?
    @State private var isCreatingBackup = false
    @State private var isExportingBackup = false
    @State private var backupExportDocument: ManualBackupFileDocument?
    @State private var backupExportFilename = "漫剧记录备份"
    @State private var pendingManualBackupTimestamp: Date?
    @State private var isImportingBackup = false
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
    private let automaticServerSync = AutomaticServerSyncCoordinator.shared

    var body: some View {
        NavigationStack {
            TabView(selection: Binding(
                get: { selectedTab },
                set: { tab in
                    updatePerformanceTab(tab)
                    selectedTab = tab
                }
            )) {
                LibraryView(
                    pendingShareURL: pendingShareURL,
                    onAdd: {
                        PerformanceDiagnostics.shared.requestPage("打开添加作品", destination: "添加作品")
                        isShowingAdd = true
                    },
                    onQuickPaste: importPastedShare,
                    onPasteShare: importPastedShare,
                    onExportBackup: exportBackup,
                    onImportBackup: { isImportingBackup = true },
                    onOpenPerformanceDiagnostics: { isShowingPerformanceDiagnostics = true },
                    onOpenServerSync: { isShowingServerSync = true }
                )
                .tabItem {
                    Label("书架", systemImage: "books.vertical.fill")
                }
                .tag(0)

                StatsView { isShowingCharacterRanking = true }
                    .tabItem {
                        Label("统计", systemImage: "chart.xyaxis.line")
                    }
                    .tag(1)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $isShowingCharacterRanking) {
                CharacterRatingRankingView()
            }
        }
        .onChange(of: selectedTab) { _, tab in updatePerformanceTab(tab) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            PerformanceDiagnostics.shared.action("键盘显示完成")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            PerformanceDiagnostics.shared.action("键盘收起完成")
        }
        .overlay {
            clipboardImportOverlay
        }
        .overlay(alignment: .top) {
            if isCreatingBackup {
                HStack(spacing: 9) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在准备备份…")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .accessibilityIdentifier("backup-preparation-toast")
            } else if let backupSuccessMessage {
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
        .sheet(isPresented: $isShowingAdd, onDismiss: {
            refreshPendingShare()
            startPendingShortcutImport()
        }) {
            AddSeriesView(initialURL: pendingShareURL, autoSaveInitialURL: presentedShareURL != nil) {
                if let pendingShareURL {
                    ShareInbox.remove(pendingShareURL)
                }
                presentedShareURL = nil
            }
            .performancePage("添加作品")
        }
        .sheet(isPresented: $isShowingPerformanceDiagnostics, onDismiss: {
            PerformanceDiagnostics.shared.setPanelVisible(false)
        }) {
            PerformanceDiagnosticsView()
        }
        .sheet(isPresented: $isShowingServerSync) {
            NavigationStack {
                ServerSyncView()
            }
        }
        .task {
            refreshPendingShare()
            startPendingShortcutImport()
            schedulePendingShareRetry()
            BackgroundMetadataRefresh.shared.resumeIfPending(in: modelContext)
            Task { @MainActor in
                await AppointmentMetadataRefreshService.refreshDueAppointments(in: modelContext)
            }
            await reuseBackupAuthorization()
            await AutomaticFileBackupService.runIfDue(context: modelContext)
            presentAutomaticBackupFailureIfNeeded()
            automaticServerSync.schedule(context: modelContext, delayNanoseconds: 250_000_000)
        }
        .onChange(of: scenePhase) { _, newPhase in
            PerformanceDiagnostics.shared.setForeground(newPhase == .active)
            if newPhase == .active {
                refreshPendingShare()
                startPendingShortcutImport()
                schedulePendingShareRetry()
                BackgroundMetadataRefresh.shared.resumeIfPending(in: modelContext)
                BackgroundMetadataRefresh.shared.reschedule()
                Task { @MainActor in
                    await AppointmentMetadataRefreshService.refreshDueAppointments(in: modelContext)
                }
                AutomaticFileBackupService.scheduleNextRun()
                Task { @MainActor in
                    await AutomaticFileBackupService.runIfDue(context: modelContext)
                    presentAutomaticBackupFailureIfNeeded()
                }
                automaticServerSync.schedule(context: modelContext, delayNanoseconds: 250_000_000)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .redFruitLibraryDidSave)) { _ in
            automaticServerSync.schedule(context: modelContext)
        }
        .onOpenURL { callbackURL in
            if let sharedURL = ShareRoute.sharedURL(from: callbackURL) {
                ShareInbox.enqueue(sharedURL)
            }
            refreshPendingShare()
            schedulePendingShareRetry()
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutImportQueue.didChange)) { _ in
            startPendingShortcutImport()
        }
        .onReceive(NotificationCenter.default.publisher(for: .searchLibraryTag)) { notification in
            guard let tag = notification.object as? String else { return }
            selectedTab = 0
            NotificationCenter.default.post(name: .applyLibraryTagSearch, object: tag)
        }
        .sheet(isPresented: $isImportingBackup) {
            BackupDocumentPicker(asCopy: true) { result in
                Task { @MainActor in
                    isImportingBackup = false
                    importBackup(result.flatMap { urls in
                        guard let url = urls.first else { return .failure(CocoaError(.fileNoSuchFile)) }
                        return .success(url)
                    })
                }
            }
        }
        .fileExporter(
            isPresented: $isExportingBackup,
            document: backupExportDocument,
            contentType: .redFruitPortableBackup,
            defaultFilename: backupExportFilename,
            onCompletion: finishManualBackupExport
        )
        .metadataRefreshAlert(metadataRefresh.report, isPresented: Binding(
            get: { metadataRefresh.report != nil && scenePhase == .active },
            set: { if !$0 { metadataRefresh.dismissReport() } }
        ))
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

    private func updatePerformanceTab(_ tab: Int) {
        let page = tab == 0 ? PerformanceDiagnostics.library : PerformanceDiagnostics.statistics
        PerformanceDiagnostics.shared.selectTab(page)
    }

    @MainActor
    private func exportBackup() {
        guard !isCreatingBackup, !isExportingBackup else { return }
        isCreatingBackup = true
        Task { @MainActor in
            defer { isCreatingBackup = false }
            do {
                await Task.yield()
                if modelContext.hasChanges { try modelContext.save() }
                let exportedAt = Date.now
                let snapshotter = LibraryBackupSnapshotActor(modelContainer: modelContext.container)
                let archive = try await snapshotter.export(exportedAt: exportedAt)
                let data = try await Task.detached(priority: .userInitiated) {
                    try PortableBackupArchive.encodedData(from: archive)
                }.value
                backupExportDocument = ManualBackupFileDocument(data: data)
                backupExportFilename = "漫剧记录备份_\(BackupDestination.timestamp(exportedAt, calendar: .autoupdatingCurrent))"
                pendingManualBackupTimestamp = exportedAt
                isExportingBackup = true
            } catch {
                fileBackupFeedback = "导出失败。\(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func reuseBackupAuthorization() async {
        guard !BackupDestination.isConfigured else { return }
        let bookmark = await Task.detached(priority: .utility) { BackupDestination.reusableBookmark() }.value
        guard let bookmark, !BackupDestination.isConfigured else { return }
        saveBackupAuthorization(bookmark)
    }

    private func saveBackupAuthorization(_ bookmark: Data) {
        UserDefaults.standard.set(bookmark, forKey: BackupDestination.authorizationKey)
        automaticBackupStatus = "自动备份目录已授权"
        AutomaticFileBackupService.scheduleNextRun()
    }

    @MainActor
    private func finishManualBackupExport(_ result: Result<URL, Error>) {
        defer {
            backupExportDocument = nil
            pendingManualBackupTimestamp = nil
        }

        switch result {
        case .success:
            if let pendingManualBackupTimestamp {
                lastFileBackupTimestamp = pendingManualBackupTimestamp.timeIntervalSince1970
            }
            showBackupSuccessToast("备份成功")
        case .failure(let error):
            guard (error as? CocoaError)?.code != .userCancelled else { return }
            fileBackupFeedback = "导出失败。\(error.localizedDescription)"
        }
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
    private func importPastedShare(_ strings: [String]) {
        guard let url = strings.lazy.compactMap(ClipboardShareDetector.redFruitURL(in:)).first else {
            clipboardFeedback = "剪贴板中没有可识别的红果作品链接。"
            return
        }
        startClipboardImport(url)
    }

    @MainActor
    private func startPendingShortcutImport() {
        guard scenePhase == .active, !isShowingAdd, clipboardImportURL == nil else { return }
        if let url = ShortcutImportQueue.first() {
            selectedTab = 0
            startClipboardImport(url)
        } else if ShortcutImportQueue.consumePasteRequest() {
            selectedTab = 0
            let pasteboard = UIPasteboard.general
            let text = pasteboard.hasStrings ? pasteboard.string : pasteboard.url?.absoluteString
            importPastedShare(text.map { [$0] } ?? [])
        }
    }

    @MainActor
    private func startClipboardImport(_ url: URL) {
        guard clipboardImportURL == nil else { return }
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
            if ShortcutImportQueue.first() == url { ShortcutImportQueue.remove(url) }
            withAnimation(.easeOut(duration: 0.2)) {
                clipboardImportURL = nil
                clipboardImportIsComplete = false
            }
            startPendingShortcutImport()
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
            let sourceFolder = url.deletingLastPathComponent()
            let didAccessFolder = sourceFolder.startAccessingSecurityScopedResource()
            Task { @MainActor in
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                    if didAccessFolder { sourceFolder.stopAccessingSecurityScopedResource() }
                }
                do {
                    let restored = try await Task.detached(priority: .userInitiated) {
                        let data = try Data(contentsOf: url, options: .mappedIfSafe)
                        if url.pathExtension.caseInsensitiveCompare("rftbackup") == .orderedSame {
                            return try PortableBackupArchive.decode(
                                data,
                                externalMediaDirectory: url.deletingLastPathComponent()
                                    .appendingPathComponent(BackupDestination.mediaFolderName, isDirectory: true)
                            )
                        }
                        let archive = try LibraryBackupArchive.decode(data)
                        archive.restoreCoverImages()
                        return PortableBackupArchive.Decoded(archive: archive)
                    }.value
                    do {
                        restored.archive.restoreCoverImages()
                        try restored.archive.restore(into: modelContext)
                        try modelContext.saveAndNotifyCloudBackup()
                    } catch {
                        modelContext.rollback()
                        throw error
                    }
                    BackgroundMetadataRefresh.shared.reschedule()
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
              !isShowingAdd, clipboardImportURL == nil else {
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

private struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext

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
    let onQuickPaste: ([String]) -> Void
    let onPasteShare: ([String]) -> Void
    let onExportBackup: () -> Void
    let onImportBackup: () -> Void
    let onOpenPerformanceDiagnostics: () -> Void
    let onOpenServerSync: () -> Void

    @AppStorage("redFruitTracker.officialRatingTrendCleaned") private var didClearLegacyRatingTrend = false
    @State private var searchText = ""
    @State private var searchScope: LibrarySearchScope = .title
    private let refresh = BackgroundMetadataRefresh.shared
    @State private var selectedSeries: SeriesRecord?
    @State private var seriesToDelete: SeriesRecord?
    @State private var deletionErrorMessage: String?
    // The quick-scroll controls observe this object, keeping swipe updates out of the full shelf body.
    @State private var libraryScrollController = LibraryScrollController()

    private var personalReviewBySeriesID: [String: String] {
        Dictionary(
            personalRecords.map { ($0.sourceSeriesID, $0.review) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private var personalBySeriesID: [String: PersonalRecord] {
        Dictionary(
            personalRecords.map { ($0.sourceSeriesID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private var verifiedSeasonCountsBySeriesID: [String: Int] {
        seasons.reduce(into: [String: Int]()) { counts, season in
            if season.isUnverifiedSeason != true {
                counts[season.sourceSeriesID, default: 0] += 1
            }
        }
    }

    var body: some View {
        // Build the lookup tables once per shelf render. Rebuilding them from inside
        // every card made a large library do repeated O(n) work during scrolling.
        let reviewBySeriesID = self.personalReviewBySeriesID
        let recordsBySeriesID = self.personalBySeriesID
        let seasonCountsBySeriesID = self.verifiedSeasonCountsBySeriesID
        let visibleSeries = series.filter {
            LibrarySearch.matches(
                title: $0.title,
                tags: $0.tagsText,
                intro: $0.intro,
                review: reviewBySeriesID[$0.sourceSeriesID] ?? "",
                query: searchText,
                scope: searchScope
            )
        }
        let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        NavigationStack {
            ZStack(alignment: .topLeading) {
                if series.isEmpty {
                    VStack(spacing: 0) {
                        LibraryHeader(
                            searchText: $searchText,
                            searchScope: $searchScope,
                            isRefreshing: refresh.isRunning,
                            progress: refresh.progress,
                            isStopping: refresh.isStopping,
                            onCancel: refresh.stop,
                            onRefreshAll: { refresh.start(in: modelContext) },
                            onExportBackup: onExportBackup,
                            onImportBackup: onImportBackup,
                            onOpenPerformanceDiagnostics: onOpenPerformanceDiagnostics,
                            onOpenServerSync: onOpenServerSync
                        )
                        LibraryEmptyState(
                            isSearching: isSearching,
                            onPasteShare: onPasteShare,
                            onCustomAdd: onAdd
                        )
                    }
                } else {
                    List {
                        LibraryHeader(
                            searchText: $searchText,
                        searchScope: $searchScope,
                            isRefreshing: refresh.isRunning,
                            progress: refresh.progress,
                            isStopping: refresh.isStopping,
                            onCancel: refresh.stop,
                            onRefreshAll: { refresh.start(in: modelContext) },
                            onExportBackup: onExportBackup,
                            onImportBackup: onImportBackup,
                            onOpenPerformanceDiagnostics: onOpenPerformanceDiagnostics,
                            onOpenServerSync: onOpenServerSync
                        )
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .id("library-top")
                            .background {
                                LibraryScrollObserver(controller: libraryScrollController)
                            }

                        if let pendingShareURL {
                            ShareImportBanner(url: pendingShareURL, onTap: onAdd)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }

                        if visibleSeries.isEmpty {
                            LibraryEmptyState(
                                isSearching: isSearching,
                                onPasteShare: onPasteShare,
                                onCustomAdd: onAdd
                            )
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        }

                        ForEach(visibleSeries) { item in
                            SeriesCard(
                                series: item,
                                seasonCount: seasonCountsBySeriesID[item.sourceSeriesID] ?? 0,
                                personal: recordsBySeriesID[item.sourceSeriesID],
                                accessibilityIdentifier: "series-card-\(item.sourceSeriesID)",
                                onSelect: {
                                    PerformanceDiagnostics.shared.requestPage(
                                        "点开作品", destination: PerformanceDiagnostics.detail(item.title)
                                    )
                                    selectedSeries = item
                                }
                            )
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .id(item.sourceSeriesID)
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
                    .scrollDismissesKeyboard(.interactively)
                    .scrollContentBackground(.hidden)
                    .padding(.top, 6)
                    .accessibilityIdentifier("library-list")
                    .background(PerformanceScrollProbe(page: PerformanceDiagnostics.library, findsList: true))
                }
            }
            .performancePage(PerformanceDiagnostics.library)
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .overlay(alignment: .bottomTrailing) {
                VStack(spacing: 10) {
                    LibraryQuickScrollControls(
                        controller: libraryScrollController,
                        hasSeries: !visibleSeries.isEmpty
                    )
                    if !visibleSeries.isEmpty {
                        QuickPasteAddButton(onPaste: { links in
                            PerformanceDiagnostics.shared.action("快捷添加作品", sampleNextFrame: true)
                            onQuickPaste(links)
                        }, onLongPress: onAdd)
                    }
                }
                .padding(.trailing, 18)
                .padding(.bottom, 16)
                .zIndex(100)
                .allowsHitTesting(true)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationDestination(item: $selectedSeries) { series in
                SeriesDetailView(series: series)
            }
            .alert("删除这部漫剧？", isPresented: Binding(
                get: { seriesToDelete != nil },
                set: { if !$0 { seriesToDelete = nil } }
            )) {
                Button("仅删除本机", role: .destructive) {
                    if let seriesToDelete {
                        delete(seriesToDelete)
                    }
                    seriesToDelete = nil
                }
                Button("删除服务器和所有设备", role: .destructive) {
                    if let seriesToDelete {
                        deleteEverywhere(seriesToDelete)
                    }
                    seriesToDelete = nil
                }
                Button("取消", role: .cancel) {
                    seriesToDelete = nil
                }
            } message: {
            Text("仅删除本机会保留服务器记录。删除服务器和所有设备会先放入服务器回收站，90 天内可以恢复。")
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
            .task {
                clearLegacyRatingTrend()
                RecentSeriesWidgetSnapshot.refresh(series: series)
            }
            .onReceive(NotificationCenter.default.publisher(for: .applyLibraryTagSearch)) { notification in
                guard let tag = notification.object as? String else { return }
                searchText = "#\(tag)"
                selectedSeries = nil
            }
            .onChange(of: searchText) { _, _ in
                libraryScrollController.hideQuickScrollAction()
            }
            .onChange(of: searchScope) { _, _ in
                libraryScrollController.hideQuickScrollAction()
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

    private func deleteEverywhere(_ series: SeriesRecord) {
        Task { @MainActor in
            do {
                try await AutomaticServerSyncCoordinator.shared.trashSeries(series.sourceSeriesID)
                delete(series)
            } catch {
                deletionErrorMessage = error.localizedDescription
            }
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

}

private struct LibraryHeader: View {
    @AppStorage("redFruitTracker.lastFileBackupTimestamp") private var lastBackupTimestamp = 0.0
    @Binding var searchText: String
    @Binding var searchScope: LibrarySearchScope
    let isRefreshing: Bool
    let progress: BatchRefreshProgress
    let isStopping: Bool
    let onCancel: () -> Void
    let onRefreshAll: () -> Void
    let onExportBackup: () -> Void
    let onImportBackup: () -> Void
    let onOpenPerformanceDiagnostics: () -> Void
    let onOpenServerSync: () -> Void
    @FocusState private var isSearchFocused: Bool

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
                    Section {
                        Button(action: onExportBackup) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("立即备份")
                                    Text(lastBackupText)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        Button(action: onImportBackup) {
                            Label("从文件恢复", systemImage: "square.and.arrow.down")
                        }
                    }
                    Section {
                        Button(action: onOpenPerformanceDiagnostics) {
                            Label("性能诊断", systemImage: "gauge")
                        }
                        .accessibilityIdentifier("performance-diagnostics-menu")
                        Button(action: onOpenServerSync) {
                            Label("服务器同步", systemImage: "cloud")
                        }
                        .accessibilityIdentifier("server-sync-menu")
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

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                TextField(searchScope.placeholder, text: $searchText)
                    .textFieldStyle(.plain)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($isSearchFocused)
                    .onSubmit { isSearchFocused = false }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("library-search-field")

                Menu {
                    ForEach(LibrarySearchScope.allCases) { scope in
                        Button {
                            searchScope = scope
                        } label: {
                            if scope == searchScope {
                                Label(scope.title, systemImage: "checkmark")
                            } else {
                                Text(scope.title)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .foregroundStyle(searchScope == .title ? Color.secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
                .frame(width: 36, height: 44)
                .accessibilityLabel("搜索范围：\(searchScope.title)")
                .accessibilityIdentifier("library-search-scope")

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 36, height: 44)
                    .accessibilityLabel("清除搜索")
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

@MainActor
private final class LibraryScrollController: ObservableObject {
    weak var scrollView: UIScrollView?
    @Published private(set) var visibleAction: LibraryQuickScrollAction?
    @Published private(set) var isScrollSettled = true

    var isScrolling: Bool { scrollView?.isDragging == true || scrollView?.isDecelerating == true }

    func scrollStarted() {
        isScrollSettled = false
    }

    func fingerMovedDown() {
        visibleAction = .top
    }

    func fingerMovedUp() {
        visibleAction = .bottom
    }

    func scrollSettled() {
        isScrollSettled = true
    }

    func hideQuickScrollAction() {
        visibleAction = nil
    }

    func scrollToTop() {
        guard let scrollView else { return }
        PerformanceDiagnostics.shared.action("返回书架顶部", sampleNextFrame: true)
        scrollView.setContentOffset(
            CGPoint(x: 0, y: -scrollView.adjustedContentInset.top),
            animated: false
        )
    }

    func scrollToBottom() {
        guard let scrollView else { return }
        PerformanceDiagnostics.shared.action("跳转书架底部", sampleNextFrame: true)
        let bottom = scrollView.contentSize.height
            - scrollView.bounds.height
            + scrollView.adjustedContentInset.bottom
        let minimum = -scrollView.adjustedContentInset.top
        scrollView.setContentOffset(CGPoint(x: 0, y: max(minimum, bottom)), animated: false)
    }
}

private enum LibraryQuickScrollAction: Equatable {
    case top
    case bottom
}

private struct LibraryQuickScrollControls: View {
    @ObservedObject var controller: LibraryScrollController
    let hasSeries: Bool

    var body: some View {
        VStack(spacing: 10) {
            if controller.visibleAction == .bottom, hasSeries {
                button("arrow.down.to.line", identifier: "library-scroll-bottom") {
                    controller.scrollToBottom()
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if controller.visibleAction == .top {
                button("arrow.up.to.line", identifier: "library-scroll-top") {
                    controller.scrollToTop()
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: controller.visibleAction)
    }

    private func button(
        _ symbol: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard controller.isScrollSettled, !controller.isScrolling else { return }
            action()
        } label: {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 48, height: 48)
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().stroke(Color.accentColor.opacity(0.3), lineWidth: 1) }
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .disabled(!controller.isScrollSettled)
        .opacity(controller.isScrollSettled ? 1 : 0.45)
        .accessibilityLabel(identifier == "library-scroll-top" ? "返回书架顶部" : "跳转到书架底部")
        .accessibilityIdentifier(identifier)
    }
}

private struct LibraryScrollObserver: UIViewRepresentable {
    let controller: LibraryScrollController

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        context.coordinator.controller = controller
        context.coordinator.attach(from: view, attempt: 0)
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        context.coordinator.controller = controller
        if context.coordinator.scrollView == nil {
            context.coordinator.attach(from: view, attempt: 0)
        }
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class ProbeView: UIView {}

    @MainActor
    final class Coordinator: NSObject {
        private enum FingerDirection: Equatable {
            case up
            case down
        }

        var controller: LibraryScrollController
        weak var scrollView: UIScrollView?
        private var lastTranslationY: CGFloat?
        private var lastReportedDirection: FingerDirection?
        private var isTrackingScroll = false

        init(parent: LibraryScrollObserver) {
            self.controller = parent.controller
        }

        func detach() {
            scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(trackScroll(_:)))
            controller.scrollSettled()
            controller.scrollView = nil
            scrollView = nil
        }

        func attach(from probe: UIView, attempt: Int) {
            guard scrollView == nil, attempt < 20 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak probe] in
                guard let self, let probe, self.scrollView == nil else { return }
                if let scrollView = Self.enclosingVerticalScrollView(for: probe) {
                    self.scrollView = scrollView
                    self.controller.scrollView = scrollView
                    scrollView.panGestureRecognizer.addTarget(self, action: #selector(self.trackScroll(_:)))
                } else {
                    self.attach(from: probe, attempt: attempt + 1)
                }
            }
        }

        private static func enclosingVerticalScrollView(for probe: UIView) -> UIScrollView? {
            var ancestor = probe.superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView,
                   scrollView.contentSize.height > scrollView.bounds.height,
                   scrollView.bounds.height > scrollView.bounds.width {
                    return scrollView
                }
                ancestor = view.superview
            }
            return nil
        }

        @objc private func trackScroll(_ gesture: UIPanGestureRecognizer) {
            guard let scrollView else { return }
            switch gesture.state {
            case .began:
                lastTranslationY = 0
                lastReportedDirection = nil
                isTrackingScroll = true
                controller.scrollStarted()
            case .changed:
                let translationY = gesture.translation(in: scrollView).y
                let previousTranslationY = lastTranslationY ?? translationY
                let translationDelta = translationY - previousTranslationY
                lastTranslationY = translationY
                guard abs(translationDelta) >= 4 else { return }
                if translationDelta < 0, lastReportedDirection != .up {
                    lastReportedDirection = .up
                    controller.fingerMovedUp()
                } else if translationDelta > 0, lastReportedDirection != .down {
                    lastReportedDirection = .down
                    controller.fingerMovedDown()
                }
            case .ended, .cancelled, .failed:
                lastTranslationY = nil
                lastReportedDirection = nil
                guard isTrackingScroll else { break }
                isTrackingScroll = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.waitForScrollToSettle()
                }
            default:
                break
            }
        }

        private func waitForScrollToSettle(attempt: Int = 0) {
            guard let scrollView else { return }
            if !scrollView.isDragging && !scrollView.isDecelerating {
                controller.scrollSettled()
                return
            }
            guard attempt < 120 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.waitForScrollToSettle(attempt: attempt + 1)
            }
        }
    }
}

private struct QuickPasteAddButton: View {
    let onPaste: ([String]) -> Void
    let onLongPress: () -> Void
    @State private var didLongPress = false

    var body: some View {
        Button(action: handleTap) {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(Color.accentColor, in: Circle())
                .overlay {
                    Circle().stroke(Color.white.opacity(0.55), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .highPriorityGesture(
            LongPressGesture(minimumDuration: 0.45, maximumDistance: 18)
                .onEnded { _ in
                    didLongPress = true
                    onLongPress()
                }
        )
        .accessibilityLabel("从剪贴板添加作品，长按手动添加")
        .accessibilityIdentifier("add-series-button")
    }

    private func handleTap() {
        guard !didLongPress else {
            didLongPress = false
            return
        }
        let text = UIPasteboard.general.hasStrings
            ? UIPasteboard.general.string
            : UIPasteboard.general.url?.absoluteString
        onPaste(text.map { [$0] } ?? [])
    }
}

private struct LibraryEmptyState: View {
    let isSearching: Bool
    let onPasteShare: ([String]) -> Void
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
                PasteButton(payloadType: String.self, onPaste: onPasteShare)
                    .accessibilityIdentifier("library-paste-share")
                    .padding(.top, 4)
                Button("手动添加", action: onCustomAdd)
                    .accessibilityIdentifier("empty-add-series-button")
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
    let seasonCount: Int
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
                                value: "\(seasonCount)季",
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

private actor CoverImageRequestStore {
    static let shared = CoverImageRequestStore()
    private var requests: [String: Task<Data?, Never>] = [:]
    private let maximumConcurrentRequests = 6
    private var activeRequests = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func data(for url: URL, key: String) async -> Data? {
        if let cached = CoverDiskCache.data(for: key) { return cached }
        if let request = requests[key] { return await request.value }
        let request = Task<Data?, Never> { await self.performRequest(for: url, key: key) }
        requests[key] = request
        let data = await request.value
        requests[key] = nil
        return data
    }

    private func performRequest(for url: URL, key: String) async -> Data? {
        await acquire()
        defer { release() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("image/jpeg,image/png,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("https://hongguoduanju.com/", forHTTPHeaderField: "Referer")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let httpResponse = response as? HTTPURLResponse,
              200..<400 ~= httpResponse.statusCode,
              data.count <= 12_000_000,
              CGImageSourceCreateWithData(data as CFData, nil) != nil else { return nil }
        CoverDiskCache.save(data, for: key)
        return data
    }

    private func acquire() async {
        await withCheckedContinuation { continuation in
            if activeRequests < maximumConcurrentRequests {
                activeRequests += 1
                continuation.resume()
            } else {
                waiters.append(continuation)
            }
        }
    }

    private func release() {
        if waiters.isEmpty {
            activeRequests = max(0, activeRequests - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}

@MainActor
private final class CoverImageLoader: ObservableObject {
    private static let maximumDisplayPixelSize = 768
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 256
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    @Published private(set) var image: UIImage?
    @Published private(set) var isLoading = false
    @Published private(set) var hasFailed = false
    private var task: Task<Void, Never>?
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

        diskReadTask = Task.detached(priority: .utility) {
            let cachedImage = CoverDiskCache.data(for: normalizedURLString).flatMap(Self.decodeImage)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.loadedURL == normalizedURLString else { return }
                self.diskReadTask = nil
                if let cachedImage {
                    Self.cacheImage(cachedImage, for: normalizedURLString)
                    self.image = cachedImage
                    self.isLoading = false
                } else {
                    self.loadFromNetwork(url, cacheKey: normalizedURLString)
                }
            }
        }
    }

    private func loadFromNetwork(_ url: URL, cacheKey: String) {
        task = Task {
            let image = await Task.detached(priority: .utility) {
                let data = await CoverImageRequestStore.shared.data(for: url, key: cacheKey)
                return data.flatMap(Self.decodeImage)
            }.value
            await MainActor.run { [weak self] in
                guard let self, self.loadedURL == cacheKey else { return }
                if let image {
                    Self.cacheImage(image, for: cacheKey)
                    self.image = image
                    self.isLoading = false
                    self.hasFailed = false
                } else {
                    self.image = nil
                    self.isLoading = false
                    self.hasFailed = true
                }
                self.task = nil
            }
        }
    }
    func retry() {
        load(urlString: loadedURL, force: true)
    }

    nonisolated private static func decodeImage(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDisplayPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: image)
    }

    private static func cacheImage(_ image: UIImage, for key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: max(cost, 1))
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
    let onOpenCharacterRanking: () -> Void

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
    @State private var statisticsDashboardSummary = StatisticsDashboardSummary.empty
    @State private var statisticsDashboardDataRevision = -1
    @State private var statisticsInputSnapshot: StatisticsDashboardInput?
    @State private var statisticsInputSnapshotRevision = -1
    @State private var openPage: StatisticsPage?
    @State private var statisticsDataRevision = 0

    private enum StatisticsPage: Identifiable {
        case ranking
        case appointments
        case filter(LibraryFilter)
        case seasonChanges

        var performanceName: String {
            switch self {
            case .ranking: return "统计｜观看类型排行"
            case .appointments: return "统计｜预约与提醒"
            case .filter(let filter): return "统计｜\(filter.title)"
            case .seasonChanges: return "统计｜季集数变化记录"
            }
        }

        var id: String {
            switch self {
            case .ranking: return "ranking"
            case .appointments: return "appointments"
            case .filter(let filter): return "filter-\(filter.rawValue)"
            case .seasonChanges: return "seasonChanges"
            }
        }
    }

    private func showStatisticsPage(_ page: StatisticsPage) {
        PerformanceDiagnostics.shared.requestPage("打开\(page.performanceName)", destination: page.performanceName)
        openPage = page
    }

    private var lastUpdateText: String {
        guard let date = snapshots.map(\.capturedAt).max() else { return "暂无更新" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private var isLoadingStatisticsDashboard: Bool {
        statisticsDashboardDataRevision != statisticsDataRevision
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
                PerformanceDiagnostics.shared.action("切换统计周期", sampleNextFrame: true)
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
            tagStatisticsControls(yearOptions: yearOptions)

            Button {
                showStatisticsPage(.ranking)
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
        let peak = summary.slices.first?.proportion ?? 1

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                TagDistributionDonut(workCount: summary.workCount, slices: summary.slices)
                tagDistributionBars(leading, peak: peak)
                    .frame(minWidth: 116)
            }
            VStack(spacing: 12) {
                TagDistributionDonut(workCount: summary.workCount, slices: summary.slices)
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
        let statisticsTaskKey = TagStatisticsRefreshKey(
            dataRevision: statisticsDataRevision,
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
                            if filter == .ratingRanking {
                                Button {
                                    PerformanceDiagnostics.shared.requestPage(
                                        "打开统计｜角色评分排行",
                                        destination: "统计｜角色评分排行"
                                    )
                                    onOpenCharacterRanking()
                                } label: {
                                    StatTile(
                                        title: "角色评分排行",
                                        value: isLoadingStatisticsDashboard
                                            ? "…"
                                            : "\(statisticsDashboardSummary.ratedCharacterCount)",
                                        symbol: "person.text.rectangle"
                                    )
                                    .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityIdentifier("stats-character-rating-ranking")
                            }

                            Button {
                                showStatisticsPage(filter == .appointments ? .appointments : .filter(filter))
                            } label: {
                                StatTile(
                                    title: filter.title,
                                    value: isLoadingStatisticsDashboard
                                        ? "…"
                                        : "\(statisticsDashboardSummary.count(for: filter))",
                                    symbol: filter.systemImage
                                )
                                .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("stats-filter-\(filter.rawValue)")
                        }
                    }

                    Button {
                        showStatisticsPage(.seasonChanges)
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
                            Text(isLoadingStatisticsDashboard
                                ? "…"
                                : "\(statisticsDashboardSummary.seasonChangeCount)")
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
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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

                    let unknownStatusCount = statisticsDashboardSummary.count(for: .unknown)
                    if !isLoadingStatisticsDashboard && unknownStatusCount > 0 {
                        Text("还有 \(unknownStatusCount) 部作品待手动选择完结状态。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    }
                    .padding(AppLayout.pageInset)
                    .background(PerformanceScrollProbe(page: PerformanceDiagnostics.statistics))
            }
            .performancePage(PerformanceDiagnostics.statistics)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
        }
        .fullScreenCover(item: $openPage) { page in
            Group {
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
                    UpdateNotificationListView(initialSegment: 1)
                case .seasonChanges:
                    NavigationStack {
                        SeasonChangeLogView(series: series)
                    }
                }
            }
            .performancePage(page.performanceName)
        }
        .task(id: statisticsTaskKey) {
            isLoadingTagStatistics = true
            let now = Date()
            let calendar = Calendar.current
            if statisticsInputSnapshotRevision != statisticsTaskKey.dataRevision {
                let snapshotStart = PerformanceDiagnostics.shared.workStarted()
                statisticsInputSnapshot = StatisticsDashboardInput.make(
                    series: series,
                    personalRecords: personalRecords,
                    episodes: episodes,
                    snapshots: snapshots
                )
                statisticsInputSnapshotRevision = statisticsTaskKey.dataRevision
                PerformanceDiagnostics.shared.workFinished("提取统计数据快照", start: snapshotStart)
            }
            guard let input = statisticsInputSnapshot else { return }
            let needsDashboardRefresh = statisticsDashboardDataRevision != statisticsTaskKey.dataRevision
            let result = await Task.detached(priority: .userInitiated) {
                let calculationStart = ProcessInfo.processInfo.systemUptime
                let tagInput = input.tagStatisticsInput
                let summary = TagStatistics.summary(
                    input: tagInput,
                    period: statisticsTaskKey.period,
                    now: now,
                    calendar: calendar
                )
                let years = TagStatistics.yearOptions(
                    in: tagInput,
                    currentYear: calendar.component(.year, from: now),
                    calendar: calendar
                )
                let dashboard = needsDashboardRefresh
                    ? StatisticsDashboardCalculator.summary(from: input)
                    : nil
                let calculationDuration = ProcessInfo.processInfo.systemUptime - calculationStart
                return (summary, years, dashboard, calculationDuration)
            }.value
            guard !Task.isCancelled else { return }
            PerformanceDiagnostics.shared.backgroundWorkFinished(
                "统计汇总、筛选计数和季集历史计数",
                duration: result.3
            )
            tagStatisticsSummary = result.0
            tagStatisticsYearOptions = result.1
            if let dashboard = result.2 {
                statisticsDashboardSummary = dashboard
                statisticsDashboardDataRevision = statisticsTaskKey.dataRevision
            }
            isLoadingTagStatistics = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .redFruitLibraryDidSave)) { _ in
            Task { @MainActor in
                await Task.yield()
                statisticsDataRevision &+= 1
            }
        }
    }

}

private struct TagStatisticsRefreshKey: Equatable, Sendable {
    let dataRevision: Int
    let period: TagStatisticsPeriod
}

private struct TagDistributionDonut: View {
    let workCount: Int
    let slices: [TagStatisticsSlice]

    var body: some View {
        ZStack {
            Chart {
                ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                    sector(for: slice.proportion)
                        .foregroundStyle(TagStatisticsBarRow.color(at: index))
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
            angularInset: 0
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
                .background(PerformanceScrollProbe(page: "统计｜观看类型排行"))
            }
        }
    }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .background(InteractiveBackGestureEnabler())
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

    @State private var selectedSeries: SeriesRecord?

    @Query(sort: \UpdateNotificationRecord.scheduledAt, order: .reverse)
    private var notifications: [UpdateNotificationRecord]
    @Query private var series: [SeriesRecord]
    @Query private var seasons: [SeasonRecord]
    @State private var selectedSegment = 0
    @State private var selectedIDs = Set<String>()
    @State private var editMode: EditMode = .inactive

    init(initialSegment: Int = 0) {
        _selectedSegment = State(initialValue: initialSegment)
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
            .background(InteractiveBackGestureEnabler())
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
            .navigationDestination(item: $selectedSeries) { work in
                SeriesDetailView(series: work)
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
            .background(PerformanceScrollProbe(page: "统计｜预约与提醒", findsList: true))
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
                if let work {
                    PerformanceDiagnostics.shared.requestPage(
                        "从提醒进入作品", destination: PerformanceDiagnostics.detail(work.title)
                    )
                    selectedSeries = work
                }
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
        item.isRead = true
    }

    private func nextSeasonNumber(for notification: UpdateNotificationRecord) -> Int {
        let number = seasons.lazy
            .filter { $0.sourceSeriesID == notification.sourceSeriesID && $0.isUnverifiedSeason != true }
            .map(\.seasonNumber)
            .max() ?? 0
        return number + 1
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

    private var personalBySeriesID: [String: PersonalRecord] {
        Dictionary(
            personalRecords.map { ($0.sourceSeriesID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private var filteredSeries: [SeriesRecord] {
        let personalBySeriesID = self.personalBySeriesID
        if filter == .ratingRanking {
            let ratings = Dictionary(personalRecords.compactMap { record in
                record.myRating.map { (record.sourceSeriesID, $0) }
            }, uniquingKeysWith: { first, _ in first })
            return series.filter { ratings[$0.sourceSeriesID] != nil }.sorted {
                let left = ratings[$0.sourceSeriesID] ?? 0
                let right = ratings[$1.sourceSeriesID] ?? 0
                if left != right { return left > right }
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.sourceSeriesID < $1.sourceSeriesID
            }
        }
        return series.filter { item in
            switch filter {
            case .all:
                return true
            case .ratingRanking:
                return false
            case .completed:
                return item.completionStatus == SeriesCompletionStatus.completed.rawValue
            case .ongoing:
                return item.completionStatus == SeriesCompletionStatus.ongoing.rawValue
            case .unknown:
                return item.completionStatus == nil
                    || item.completionStatus == SeriesCompletionStatus.unknown.rawValue
            case .appointments:
                return personalBySeriesID[item.sourceSeriesID]?.nextSeasonDate != nil
            case .followed:
                return personalBySeriesID[item.sourceSeriesID]?.followsUpdates == true
            case .serializing:
                return item.isSerializing && item.completionStatus != SeriesCompletionStatus.completed.rawValue
            case .unstarted, .watching, .finished, .paused, .dropped:
                return ShelfState.resolve(
                    personalBySeriesID[item.sourceSeriesID]?.localShelfState
                ).rawValue == filter.rawValue
            }
        }
    }

    var body: some View {
        let visibleSeries = filteredSeries
        let personalBySeriesID = self.personalBySeriesID
        let verifiedSeasonCounts = seasons.reduce(into: [String: Int]()) { counts, season in
            if season.isUnverifiedSeason != true {
                counts[season.sourceSeriesID, default: 0] += 1
            }
        }
        return Group {
            if visibleSeries.isEmpty {
                ContentUnavailableView(
                    filter.title,
                    systemImage: filter.systemImage,
                    description: Text(filter == .ratingRanking ? "为作品填上我的评分后，就会出现在这里。" : "暂时没有符合条件的作品")
                )
            } else {
                List(visibleSeries) { item in
                    SeriesCard(
                        series: item,
                        seasonCount: verifiedSeasonCounts[item.sourceSeriesID] ?? 0,
                        personal: personalBySeriesID[item.sourceSeriesID],
                        accessibilityIdentifier: "filtered-series-\(item.sourceSeriesID)",
                        onSelect: {
                            PerformanceDiagnostics.shared.requestPage(
                                "从统计点开作品", destination: PerformanceDiagnostics.detail(item.title)
                            )
                            selectedSeries = item
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(PerformanceScrollProbe(page: "统计｜\(filter.title)", findsList: true))
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .background(InteractiveBackGestureEnabler())
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle(filter.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") {
                    PerformanceDiagnostics.shared.requestPage("关闭统计列表", destination: PerformanceDiagnostics.statistics)
                    dismiss()
                }
                    .accessibilityIdentifier("filtered-series-close")
            }
        }
        .navigationDestination(item: $selectedSeries) { item in
            SeriesDetailView(series: item)
        }
    }
}

private struct SeasonChangeFile: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let data: Data

    init(text: String) {
        data = Data(text.utf8)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct SeasonChangeLogView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \OfficialSnapshot.capturedAt, order: .reverse) private var snapshots: [OfficialSnapshot]
    @State private var exportDocument: SeasonChangeFile?
    @State private var showingExporter = false
    @State private var pendingDeletion: SeasonCountChange?
    @State private var showingDeleteConfirmation = false
    @State private var errorMessage = ""
    @State private var showingError = false

    let series: [SeriesRecord]

    var body: some View {
        let changes = SeasonChangeHistory.changes(from: snapshots)
        let titles = Dictionary(series.map { ($0.sourceSeriesID, $0.title) }, uniquingKeysWith: { first, _ in first })

        Group {
            if changes.isEmpty {
                ContentUnavailableView(
                    "暂无变化记录",
                    systemImage: "arrow.triangle.2.circlepath",
                    description: Text("公开资料更新后，季数或集数发生变化时会记录在这里")
                )
            } else {
                List(changes) { change in
                    let title = titles[change.sourceSeriesID] ?? "未命名作品"
                    let details = detailLines(for: change)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top) {
                            Text(title).font(.headline)
                            Spacer()
                            Menu {
                                Button("保存到文件", systemImage: "square.and.arrow.down") {
                                    let lines = [title, changeTime(change)] + details
                                    exportDocument = SeasonChangeFile(text: lines.joined(separator: "\n"))
                                    showingExporter = true
                                }
                                Button("删除记录", systemImage: "trash", role: .destructive) {
                                    pendingDeletion = change
                                    showingDeleteConfirmation = true
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .font(.title3)
                                    .accessibilityLabel("记录选项")
                            }
                        }
                        ForEach(details, id: \.self) { line in
                            Text(line).font(.subheadline)
                        }
                        Text(changeTime(change))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    .swipeActions {
                        Button("删除", systemImage: "trash", role: .destructive) {
                            pendingDeletion = change
                            showingDeleteConfirmation = true
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .background(PerformanceScrollProbe(page: "统计｜季集数变化记录", findsList: true))
            }
        }
        .navigationTitle("季集数变化记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("返回") { dismiss() }
                    .accessibilityIdentifier("season-change-log-back")
            }
        }
        .fileExporter(
            isPresented: $showingExporter,
            document: exportDocument,
            contentType: .plainText,
            defaultFilename: "季集数变化"
        ) { result in
            if case .failure(let error) = result { showError(error) }
        }
        .alert("删除这条变化记录？", isPresented: $showingDeleteConfirmation) {
            Button("取消", role: .cancel) { pendingDeletion = nil }
            Button("删除", role: .destructive) { deleteChange() }
        }
        .alert("操作失败", isPresented: $showingError) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func detailLines(for change: SeasonCountChange) -> [String] {
        func countDescription(_ count: Int?) -> String {
            count.map { "\($0) 集" } ?? "集数未记录"
        }
        var lines = [
            "总季数：\(countText(change.previousSeasonCount)) → \(countText(change.currentSeasonCount))",
            "总集数：\(countText(change.previousEpisodeCount)) → \(countText(change.currentEpisodeCount))"
        ]
        guard let comparison = change.comparison else {
            return lines + ["旧记录未保存分季明细"]
        }
        for number in comparison.seasonNumbers {
            let before = comparison.before[number]
            let after = comparison.after[number]
            let prefix = "第\(number)季"
            if let before, let after, before > 0 {
                let action = after < before ? "删减 \(before - after) 集"
                    : after > before ? "增加 \(after - before) 集" : "集数未变"
                lines.append("\(prefix)：\(before) → \(after) 集（\(action)）")
            } else if let after {
                let action = before == nil ? "新增" : "集数已确认"
                lines.append("\(prefix)\(action) · \(countDescription(after > 0 ? after : nil))")
            } else {
                lines.append("\(prefix)：原记录 \(countDescription(before.flatMap { $0 > 0 ? $0 : nil }))，本次未核实并暂不计入")
            }
        }
        return lines
    }

    private func changeTime(_ change: SeasonCountChange) -> String {
        change.capturedAt.formatted(date: .abbreviated, time: .shortened)
    }

    private func deleteChange() {
        guard let change = pendingDeletion else { return }
        pendingDeletion = nil
        if let snapshot = snapshots.first(where: {
            $0.sourceSeriesID == change.sourceSeriesID && $0.capturedAt == change.capturedAt
        }) {
            let previous = snapshot.isSeasonChangeHidden
            snapshot.isSeasonChangeHidden = true
            do {
                try modelContext.saveAndNotifyCloudBackup()
            } catch {
                snapshot.isSeasonChangeHidden = previous
                showError(error)
                return
            }
        }
    }

    private func showError(_ error: Error) {
        errorMessage = error.localizedDescription
        showingError = true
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
    @State private var detectedSourceContentID: String?
    @State private var detectedSourceGroupID: String?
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
                        identifier: "add-next-season-date-picker",
                        dateUnknown: $nextSeasonDateUnknown
                    )

                    Toggle("手动添加季", isOn: $includeFirstSeason)
                        .accessibilityIdentifier("manual-season-toggle")
                        .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)
                    if includeFirstSeason {
                        Stepper("第\(firstSeasonNumber)季", value: $firstSeasonNumber, in: 1...SeasonDiscoveryLimits.maximumSeasons)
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
                        .disabled(isFetching)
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
        detectedSourceContentID = nil
        detectedSourceGroupID = nil
        detectedSeasons = []

        Task {
            do {
                let metadata = try await PublicMetadataService.shared.fetch(
                    from: url,
                    mode: compactAutoImport ? .quickImport : .full
                )
                await MainActor.run {
                    guard lastFetchedURL == normalizedURL else { return }
                    detectedTitle = metadata.title ?? TitleNormalizer.fallback(from: url) ?? ""
                    detectedSourceContentID = metadata.sourceContentID
                    detectedSourceGroupID = metadata.sourceGroupID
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
                    nextSeasonDate = metadata.nextSeasonDate
                    nextSeasonDateUnknown = metadata.nextSeasonDateUnknown
                    detectedSeasons = metadata.seasons
                    if compactAutoImport {
                        onCompactAutoImportProgress("资料已读取，正在保存到书架…", 0.72)
                    }
                    includeFirstSeason = false
                    let coverNotice = metadata.coverURL == nil && !metadata.coverCandidates.isEmpty
                        ? "未自动采用不确定的图片，请在候选封面中选择人物海报。"
                        : nil
                    let metadataNotice = metadata.seasons.isEmpty
                        ? "已读取公开资料，请核对后保存。"
                        : "已读取公开资料和 \(metadata.seasons.count) 季分集信息，请核对后保存。"
                    let seasonNotice = metadata.seasonRefreshIssues.isEmpty
                        ? nil : metadata.seasonRefreshIssues.joined(separator: "\n")
                    notice = [metadataNotice, coverNotice, seasonNotice]
                        .compactMap { $0 }
                        .joined(separator: " ")
                    isFetching = false
                    autoSaveIfNeeded()
                }
            } catch {
                await MainActor.run {
                    guard lastFetchedURL == normalizedURL else { return }
                    if let metadataError = error as? PublicMetadataError,
                       case .reservationShareIgnored = metadataError {
                        detectedTitle = ""
                        detectedSeasons = []
                        notice = metadataError.localizedDescription
                        isFetching = false
                        if compactAutoImport {
                            onCompactAutoImportFinished("预约链接已忽略")
                        }
                        return
                    }
                    detectedTitle = TitleNormalizer.fallback(from: url) ?? ""
                    detectedSeasons = []
                    includeFirstSeason = false
                    notice = "没有读到完整公开资料，可以保存链接后再补充。"
                    isFetching = false
                    if let metadataError = error as? MetadataRefreshError, metadataError.step == "读取作者作品" {
                        notice = metadataError.localizedDescription
                        if compactAutoImport {
                            onCompactAutoImportFinished("作者作品导入失败 · \(metadataError.localizedDescription)")
                        }
                        return
                    }
                    if autoSaveInitialURL {
                        if compactAutoImport {
                            onCompactAutoImportFinished("导入失败：\(error.localizedDescription)")
                        }
                        return
                    }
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

    private func linkRelatedWork(_ target: SeriesRecord, to relatedToSeriesID: String) throws {
        guard target.sourceSeriesID != relatedToSeriesID else { return }
        let relatedDescriptor = FetchDescriptor<SeriesRecord>(
            predicate: #Predicate<SeriesRecord> { $0.sourceSeriesID == relatedToSeriesID }
        )
        guard let relatedWork = try modelContext.fetch(relatedDescriptor).first else { return }
        let groupKey = RelatedIPGroup.key(
            existingKey: relatedWork.relatedIPKey,
            sourceSeriesID: relatedWork.sourceSeriesID
        )
        if let previousKey = target.relatedIPKey?.nilIfBlank, previousKey != groupKey {
            let previousGroupDescriptor = FetchDescriptor<SeriesRecord>(
                predicate: #Predicate<SeriesRecord> { $0.relatedIPKey == previousKey }
            )
            for member in try modelContext.fetch(previousGroupDescriptor) {
                member.relatedIPKey = groupKey
                member.updatedAt = .now
            }
        }
        relatedWork.relatedIPKey = groupKey
        relatedWork.updatedAt = .now
        target.relatedIPKey = groupKey
        target.updatedAt = .now
    }

    private func save() {
        guard !isFetching else { return }
        guard let sourceURL = URLExtractor.firstURL(in: sourceURLText) else {
            errorMessage = "请先粘贴有效的红果分享链接。"
            return
        }

        let identity = SeriesImportIdentity(
            title: detectedTitle, fallbackURL: sourceURL,
            sourceContentID: detectedSourceContentID,
            sourceGroupID: detectedSourceGroupID
        )
        let cleanTitle = identity.baseTitle.isEmpty ? "待补充作品" : identity.baseTitle
        let cleanURL = sourceURL.absoluteString
        let canScheduleNextSeason = completionStatus != SeriesCompletionStatus.completed.rawValue
        let knownSeasonIDs = Set(detectedSeasons.compactMap { season in
            season.sourceURL.flatMap(URL.init(string:)).flatMap(HTMLMetadata.officialSeriesID(in:))
        })

        do {
            if let record = try SeriesRecordLookup.existing(
                matching: identity,
                in: modelContext,
                knownSeasonIDs: knownSeasonIDs
            ) {
                if record.relatedIPKey == nil, let groupKey = identity.groupKey { record.relatedIPKey = groupKey }
                if let relatedToSeriesID {
                    guard record.sourceSeriesID != relatedToSeriesID else {
                        errorMessage = "请选择另一部作品进行关联。"
                        return
                    }
                    try linkRelatedWork(record, to: relatedToSeriesID)
                    try modelContext.saveAndNotifyCloudBackup()
                    onSaved()
                    dismiss()
                    return
                }
                try mergeDetectedSeasons(
                    detectedSeasons,
                    for: record.sourceSeriesID,
                    fallbackURL: cleanURL
                )
                let duplicateSourceID = record.sourceSeriesID
                if let nextSeasonDate {
                    let personal = try modelContext.fetch(FetchDescriptor<PersonalRecord>(
                        predicate: #Predicate<PersonalRecord> { $0.sourceSeriesID == duplicateSourceID }
                    )).first ?? PersonalRecord(sourceSeriesID: record.sourceSeriesID)
                    if personal.modelContext == nil { modelContext.insert(personal) }
                    personal.nextSeasonDate = nextSeasonDate
                    personal.nextSeasonDateUnknown = false
                    personal.updatedAt = .now
                } else if nextSeasonDateUnknown {
                    let personal = try modelContext.fetch(FetchDescriptor<PersonalRecord>(
                        predicate: #Predicate<PersonalRecord> { $0.sourceSeriesID == duplicateSourceID }
                    )).first ?? PersonalRecord(sourceSeriesID: record.sourceSeriesID)
                    if personal.modelContext == nil { modelContext.insert(personal) }
                    personal.nextSeasonDate = nil
                    personal.nextSeasonDateUnknown = true
                    personal.updatedAt = .now
                }
                syncAppointmentNotification(
                    seriesID: record.sourceSeriesID,
                    title: record.title,
                    date: nextSeasonDate,
                    isDateUnknown: nextSeasonDateUnknown
                )
                record.createdAt = .now
                try modelContext.saveAndNotifyCloudBackup()
                BackgroundMetadataRefresh.shared.reschedule()
                RecentSeriesWidgetSnapshot.refresh(context: modelContext)
                schedulePostImportMetadataRefresh(sourceID: duplicateSourceID)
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

            let sourceID = identity.sourceID
            let target = SeriesRecord(
                sourceSeriesID: sourceID,
                title: cleanTitle,
                sourceURL: cleanURL.nilIfBlank
            )
            if let groupKey = identity.groupKey { target.relatedIPKey = groupKey }
            if let relatedToSeriesID {
                try linkRelatedWork(target, to: relatedToSeriesID)
            }
            modelContext.insert(target)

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
            target.completionStatus = completionStatus
            target.isSerializing = canScheduleNextSeason && isSerializing
            target.updatedAt = .now

            var personalDescriptor = FetchDescriptor<PersonalRecord>(
                predicate: #Predicate<PersonalRecord> { $0.sourceSeriesID == sourceID }
            )
            personalDescriptor.fetchLimit = 1
            let personalRecords = try modelContext.fetch(personalDescriptor)
            if let personal = personalRecords.first(where: { $0.sourceSeriesID == sourceID }) {
                personal.localShelfState = shelfState
                personal.viewingStatusChangedAt = shelfState == ShelfState.unstarted.rawValue ? nil : .now
                personal.followsUpdates = canScheduleNextSeason && followsUpdates
                personal.followedAt = personal.followsUpdates ? .now : nil
                personal.nextSeasonDate = nextSeasonDate
                personal.nextSeasonDateUnknown = nextSeasonDateUnknown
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
                personal.nextSeasonDate = nextSeasonDate
                personal.nextSeasonDateUnknown = nextSeasonDateUnknown
                personal.myRating = personalRating.map(RatingScale.normalized)
                personal.review = myReview.trimmingCharacters(in: .whitespacesAndNewlines)
                modelContext.insert(personal)
            }

            if let nextSeasonDate {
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
            } else if nextSeasonDateUnknown {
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
            } else {
                let notificationDescriptor = FetchDescriptor<UpdateNotificationRecord>(
                    predicate: #Predicate<UpdateNotificationRecord> { $0.sourceSeriesID == sourceID }
                )
                if let existingNotification = try modelContext.fetch(notificationDescriptor).first {
                    modelContext.delete(existingNotification)
                    UpdateNotificationService.cancelAppointment(seriesID: sourceID)
                }
            }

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

            try mergeDetectedSeasons(importedSeasons, for: sourceID, fallbackURL: cleanURL)

            if officialHeatScore != nil || officialHeatText.nilIfBlank != nil || !importedSeasons.isEmpty {
                let snapshot = OfficialSnapshot(sourceSeriesID: sourceID)
                snapshot.officialHeatScore = officialHeatScore
                snapshot.officialHeatText = officialHeatText.nilIfBlank
                if !importedSeasons.isEmpty {
                    snapshot.seasonCount = importedSeasons.count
                    snapshot.episodeCount = SeasonCountComparison.episodeTotal(
                        Dictionary(importedSeasons.map { ($0.seasonNumber, $0.updatedEpisodeCount(existing: 0)) },
                                   uniquingKeysWith: { first, _ in first })
                    )
                }
                modelContext.insert(snapshot)
            }

            try modelContext.saveAndNotifyCloudBackup()
            BackgroundMetadataRefresh.shared.reschedule()
            RecentSeriesWidgetSnapshot.refresh(context: modelContext)
            schedulePostImportMetadataRefresh(sourceID: sourceID)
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

    private func schedulePostImportMetadataRefresh(sourceID: String) {
        guard compactAutoImport else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard let series = try? modelContext.fetch(
                FetchDescriptor<SeriesRecord>(
                    predicate: #Predicate<SeriesRecord> { $0.sourceSeriesID == sourceID }
                )
            ).first else { return }
            _ = try? await MetadataRefreshService.refresh(series, in: modelContext)
            BackgroundMetadataRefresh.shared.reschedule()
            RecentSeriesWidgetSnapshot.refresh(context: modelContext)
        }
    }

    private func mergeDetectedSeasons(
        _ importedSeasons: [PublicSeasonMetadata],
        for sourceID: String,
        fallbackURL: String
    ) throws {
        guard !importedSeasons.isEmpty else { return }
        let existingSeasons = try modelContext.fetch(FetchDescriptor<SeasonRecord>(
            predicate: #Predicate<SeasonRecord> { $0.sourceSeriesID == sourceID }
        ))
        let existingEpisodes = try modelContext.fetch(FetchDescriptor<EpisodeRecord>(
            predicate: #Predicate<EpisodeRecord> { $0.sourceSeriesID == sourceID }
        ))

        for metadataSeason in importedSeasons {
            let season = existingSeasons.first {
                $0.sourceSeriesID == sourceID && $0.seasonNumber == metadataSeason.seasonNumber
            } ?? SeasonRecord(sourceSeriesID: sourceID, seasonNumber: metadataSeason.seasonNumber)
            if !existingSeasons.contains(where: { $0 === season }) { modelContext.insert(season) }
            season.title = metadataSeason.title ?? "第\(metadataSeason.seasonNumber)季"
            if metadataSeason.isOfficialSeason {
                season.isManualSeason = false
                season.isUnverifiedSeason = false
            }
            season.episodeCount = metadataSeason.updatedEpisodeCount(existing: season.episodeCount)
            season.sourceURL = metadataSeason.sourceURL ?? fallbackURL.nilIfBlank ?? season.sourceURL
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
                if !existingEpisodes.contains(where: { $0 === episode }) { modelContext.insert(episode) }
                if let title = metadataEpisode.title, !title.isEmpty { episode.title = title }
                if let webURL = metadataEpisode.webURL { episode.webURL = webURL }
            }
        }
    }

    private func syncAppointmentNotification(
        seriesID: String,
        title: String,
        date: Date?,
        isDateUnknown: Bool
    ) {
        guard date != nil || isDateUnknown else { return }
        do {
            let descriptor = FetchDescriptor<UpdateNotificationRecord>(
                predicate: #Predicate<UpdateNotificationRecord> { $0.sourceSeriesID == seriesID }
            )
            let existing = try modelContext.fetch(descriptor).first
            let notification = existing ?? UpdateNotificationRecord(
                sourceSeriesID: seriesID,
                title: title,
                scheduledAt: date ?? .distantFuture,
                isDateUnknown: isDateUnknown
            )
            if existing == nil { modelContext.insert(notification) }
            notification.title = title
            notification.scheduledAt = date ?? .distantFuture
            notification.isDateUnknown = isDateUnknown
            notification.isRead = false
            if let date {
                Task {
                    await UpdateNotificationService.scheduleAppointment(
                        seriesID: seriesID,
                        title: title,
                        date: date
                    )
                }
            } else {
                UpdateNotificationService.cancelAppointment(seriesID: seriesID)
            }
        } catch {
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
