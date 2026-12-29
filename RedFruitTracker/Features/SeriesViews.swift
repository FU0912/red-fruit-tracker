import Foundation
import AVFoundation
import AVKit
import PhotosUI
import SwiftData
import SwiftUI
import UIKit

private enum CharacterEditorFocus: Hashable {
    case name(String)
    case identity(String)
}

struct SeriesDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    let series: SeriesRecord

    @Query(sort: \SeasonRecord.seasonNumber)
    private var allSeasons: [SeasonRecord]

    @Query
    private var personalRecords: [PersonalRecord]

    @Query
    private var allSeries: [SeriesRecord]

    @AppStorage private var allowsFileAttachments: Bool
    @State private var relatedWorksVisibility: Bool?

    @State private var isIntroExpanded = false
    @State private var notice: String?
    @State private var personalSaveError: String?
    @State private var pendingBrowserFallbackURL: URL?
    @State private var isShowingSeriesEdit = false
    @State private var revealedCharacterID: String?
    @State private var expandedCharacterID: String?
    @State private var newlyAddedCharacterID: String?
    @State private var reviewMentions = ReviewMentionSession()
    @State private var characterIDToDelete: String?
    @State private var characterNameDrafts: [String: String] = [:]
    @State private var characterIdentityDrafts: [String: String] = [:]
    @FocusState private var focusedCharacterField: CharacterEditorFocus?
    @State private var isShowingRelatedSeriesAdd = false
    @State private var isRefreshingSeries = false
    @State private var refreshReport: MetadataRefreshReport?
    @State private var selectedSeasonNumber: Int?
    @State private var copySuccessMessage: String?
    @State private var copySuccessTask: Task<Void, Never>?

    init(series: SeriesRecord) {
        self.series = series

        let sourceSeriesID = series.sourceSeriesID
        _allowsFileAttachments = AppStorage(wrappedValue: false, "redFruitTracker.detail.allowsFileAttachments.\(sourceSeriesID)")
        _allSeasons = Query(
            filter: #Predicate<SeasonRecord> { season in
                season.sourceSeriesID == sourceSeriesID
            },
            sort: \SeasonRecord.seasonNumber
        )
        _personalRecords = Query(
            filter: #Predicate<PersonalRecord> { personal in
                personal.sourceSeriesID == sourceSeriesID
            }
        )
        if let relatedIPKey = series.relatedIPKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !relatedIPKey.isEmpty {
            _allSeries = Query(
                filter: #Predicate<SeriesRecord> { record in
                    record.relatedIPKey == relatedIPKey
                },
                sort: \SeriesRecord.createdAt,
                order: .reverse
            )
        } else {
            _allSeries = Query(
                filter: #Predicate<SeriesRecord> { record in
                    record.sourceSeriesID == sourceSeriesID
                },
                sort: \SeriesRecord.createdAt,
                order: .reverse
            )
        }
    }

    private var seasons: [SeasonRecord] {
        allSeasons.filter { $0.isUnverifiedSeason != true }
    }

    private var personalRecord: PersonalRecord? {
        personalRecords.first { $0.sourceSeriesID == series.sourceSeriesID }
    }

    var body: some View {
        let performancePage = PerformanceDiagnostics.detail(series.title)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: AppLayout.sectionSpacing) {
                    detailHeader
                    introSection
                    if isShowingRelatedWorks {
                        relatedWorksSection
                    }
                    RelatedScreenshotSection(series: series, allowsFileAttachments: allowsFileAttachments)
                    personalSection()
                }
                .padding(.horizontal, AppLayout.pageInset)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .background(PerformanceScrollProbe(page: performancePage))
            }
            .onChange(of: newlyAddedCharacterID) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.22)) {
                    proxy.scrollTo(id, anchor: .center)
                }
                newlyAddedCharacterID = nil
            }
        }
        .performancePage(performancePage)
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .reviewMentionSuggestions(reviewMentions)
        .background(DetailTheme.background.ignoresSafeArea())
        .background(InteractiveBackGestureEnabler())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(DetailTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar, .bottomBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        PerformanceDiagnostics.shared.requestPage("编辑作品", destination: "编辑作品｜\(series.title)")
                        isShowingSeriesEdit = true
                    } label: {
                        Label("编辑作品", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("edit-series-button")

                    Button(action: refreshSeries) {
                        Label(isRefreshingSeries ? "正在更新此作品…" : "更新此作品", systemImage: "arrow.clockwise")
                    }
                    .disabled(isRefreshingSeries)
                    .accessibilityIdentifier("refresh-series-button")

                    Button {
                        PerformanceDiagnostics.shared.action("切换相关作品显示", sampleNextFrame: true)
                        relatedWorksVisibility = !isShowingRelatedWorks
                    } label: {
                        Label(isShowingRelatedWorks ? "隐藏相关作品" : "打开相关作品", systemImage: "link")
                    }

                    Button {
                        allowsFileAttachments.toggle()
                    } label: {
                        Label(allowsFileAttachments ? "关闭文件上传" : "允许上传文件", systemImage: "doc.badge.plus")
                    }
                } label: {
                    if isRefreshingSeries {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                .menuOrder(.fixed)
                .accessibilityLabel(isRefreshingSeries ? "作品选项，正在更新" : "作品选项")
                .accessibilityIdentifier("series-options-menu")
            }
        }
        .overlay(alignment: .top) {
            if let copySuccessMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(copySuccessMessage)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.quaternary, lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(30)
                .accessibilityIdentifier("copy-title-success-toast")
            }
        }
        .sheet(isPresented: $isShowingSeriesEdit) {
            EditSeriesView(series: series)
                .performancePage("编辑作品｜\(series.title)")
        }
        .confirmationDialog(
            "删除这个角色的评分与点评？",
            isPresented: Binding(
                get: { characterIDToDelete != nil },
                set: { if !$0 { characterIDToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除角色", role: .destructive) {
                if let characterIDToDelete {
                    deleteCharacter(characterIDToDelete, from: personalRecord)
                }
                characterIDToDelete = nil
            }
            .accessibilityIdentifier("confirm-delete-character")
            Button("取消", role: .cancel) { characterIDToDelete = nil }
        }
        .metadataRefreshAlert(refreshReport, isPresented: Binding(
            get: { refreshReport != nil && scenePhase == .active },
            set: { if !$0 { refreshReport = nil } }
        ))
        .alert("提示", isPresented: Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        )) {
            if let pendingBrowserFallbackURL {
                Button("用浏览器打开") {
                    openURL(pendingBrowserFallbackURL)
                    self.pendingBrowserFallbackURL = nil
                    notice = nil
                }
                Button("取消", role: .cancel) {
                    self.pendingBrowserFallbackURL = nil
                    notice = nil
                }
            } else {
                Button("好", role: .cancel) { notice = nil }
            }
        } message: {
            Text(notice ?? "")
        }
        .task {
            ensurePersonalRecord()
            if let personalRecord,
               personalRecord.nextSeasonDate != nil || personalRecord.nextSeasonDateUnknown == true {
                updateAppointmentNotification(for: personalRecord, date: personalRecord.nextSeasonDate)
            }
        }
        .onDisappear {
            copySuccessTask?.cancel()
            commitCharacterDrafts(for: personalRecord)
            flushPersonalChanges()
        }
        .onChange(of: focusedCharacterField) { previous, current in
            guard previous != current, let previous else { return }
            commitCharacterDraft(previous, for: personalRecord)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { flushPersonalChanges() }
        }
    }

    private func refreshSeries() {
        guard !isRefreshingSeries else { return }
        PerformanceDiagnostics.shared.action("更新此作品", sampleNextFrame: true)
        let workTitle = "《\(series.title)》"
        isRefreshingSeries = true

        Task { @MainActor in
            defer { isRefreshingSeries = false }
            do {
                switch try await MetadataRefreshService.refresh(series, in: modelContext) {
                case .updated(let issues):
                    RecentSeriesWidgetSnapshot.refresh(context: modelContext)
                    refreshReport = MetadataRefreshReport(
                        title: "更新完成",
                        summary: issues.isEmpty
                            ? "\(workTitle)的公开资料已更新。"
                            : "\(workTitle)已保存已核实的资料。季集核对结果和未完成项目如下。",
                        errors: issues
                    )
                case .alreadyRunning:
                    refreshReport = MetadataRefreshReport(
                        title: "正在更新", summary: "\(workTitle)正在更新。", errors: []
                    )
                case .removed:
                    refreshReport = MetadataRefreshReport(
                        title: "更新已停止", summary: "\(workTitle)已从书架移除。", errors: []
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                refreshReport = MetadataRefreshReport(
                    title: "更新失败", summary: workTitle, errors: [error.localizedDescription]
                )
            }
        }
    }

    private var detailHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                ZStack(alignment: .topTrailing) {
                    CoverView(urlString: series.coverURL, title: series.title, width: 132, height: 184)
                        .accessibilityIdentifier("series-detail-cover")
                    if series.isSerializing && completionStatus != .completed {
                        SerialStatusBadge()
                            .padding(7)
                    }
                }
                .fixedSize()

                VStack(alignment: .leading, spacing: 12) {
                    Button(action: copySeriesTitle) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(series.title)
                                    .font(.title2.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(4)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("series-detail-title")
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: AppLayout.minimumControlHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制作品名称")
                    .accessibilityIdentifier("copy-series-title")

                    officialMetadataSection
                    originalWorkSection
                }
                .frame(maxWidth: .infinity, minHeight: 184, alignment: .topLeading)
                .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, minHeight: 184, alignment: .topLeading)

            if let url = redFruitURL {
                Button {
                    openRedFruitApp(url)
                } label: {
                    Label("打开红果漫剧", systemImage: "play.rectangle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(DetailTheme.accent)
                .accessibilityIdentifier("open-red-fruit-button")
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 6)
    }

    private var relatedSeries: [SeriesRecord] {
        guard let key = series.relatedIPKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return []
        }
        let normalizedKey = key.lowercased()
        return allSeries.filter {
            $0.sourceSeriesID != series.sourceSeriesID
                && $0.relatedIPKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedKey
        }
    }

    private var isShowingRelatedWorks: Bool {
        relatedWorksVisibility ?? !relatedSeries.isEmpty
    }

    @ViewBuilder
    private var originalWorkSection: some View {
        if let title = series.originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("相关原著")
                    .font(.headline)
                    .foregroundStyle(.white)
                HStack(spacing: 12) {
                    CoverView(urlString: series.originalCoverURL, title: title, width: 58, height: 82)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        HStack(spacing: 5) {
                            Text("原著小说")
                            if let status = series.originalStatus, !status.isEmpty { Text("· \(status)") }
                            if let rating = series.originalRating { Text("· \(String(format: "%.1f", rating))分") }
                        }
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                    }
                    Spacer(minLength: 0)
                    if let originalURL = series.originalURL.flatMap(URL.init(string:)) {
                        Link("去阅读", destination: originalURL)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DetailTheme.accent)
                    }
                }
                .padding(12)
                .background(DetailTheme.cell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var relatedWorksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("相关作品")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                if !relatedSeries.isEmpty {
                    Button {
                        isShowingRelatedSeriesAdd = true
                    } label: {
                        Label("添加同 IP", systemImage: "plus")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(DetailTheme.accent)
                    .accessibilityIdentifier("add-related-series-button")
                }
            }

            if relatedSeries.isEmpty {
                Button {
                    isShowingRelatedSeriesAdd = true
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "link.badge.plus")
                            .font(.title3)
                        Text("添加相关作品")
                            .font(.subheadline.weight(.medium))
                        Text("粘贴红果分享内容，自动读取并关联")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(maxWidth: .infinity, minHeight: 84)
                    .background(DetailTheme.cell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("add-related-series-button")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(relatedSeries) { related in
                            NavigationLink {
                                SeriesDetailView(series: related)
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    ZStack(alignment: .topTrailing) {
                                        CoverView(
                                            urlString: related.coverURL,
                                            title: related.title,
                                            width: 116,
                                            height: 164
                                        )
                                        Text("同 IP")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 5)
                                            .background(.black.opacity(0.62), in: Capsule())
                                            .padding(7)
                                    }
                                    Text(related.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                        .frame(width: 116, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("同 IP：\(related.title)")
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("related-works-section")
        .sheet(isPresented: $isShowingRelatedSeriesAdd) {
            AddSeriesView(initialURL: nil, relatedToSeriesID: series.sourceSeriesID) {}
        }
    }

    private var officialMetadataSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            FixedWorkMetricGrid(metrics: [
                WorkMetric(
                    id: "official-rating",
                    label: "官方",
                    value: series.officialRating.map { String(format: "%.1f", $0) } ?? "暂无评分",
                    tint: .orange,
                    symbol: "star.fill"
                ),
                WorkMetric(
                    id: "personal-rating",
                    label: "我的",
                    value: personalRecord?.myRating.map { String(format: "%.1f", $0) } ?? "未评分",
                    tint: .blue,
                    symbol: "person.fill"
                ),
                WorkMetric(
                    id: "official-heat",
                    label: "热度",
                    value: compactHeatText,
                    tint: .pink,
                    symbol: "flame.fill"
                ),
            ], usesDarkAppearance: true)

            TagFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                DetailPill(
                    text: completionStatusText,
                    systemImage: completionStatusSymbol,
                    tint: completionStatusTint
                )
                .accessibilityIdentifier("completion-status")

                if series.isSerializing && completionStatus != .completed {
                    DetailPill(
                        text: "连载中",
                        systemImage: "dot.radiowaves.left.and.right",
                        tint: .orange
                    )
                    .accessibilityIdentifier("detail-serial-status")
                }

                DetailPill(
                    text: shelfState.title,
                    systemImage: shelfState.systemImage,
                    tint: shelfStateTint
                )
                .accessibilityIdentifier("detail-shelf-state")

                if personalRecord?.followsUpdates == true {
                    DetailPill(text: "追更", systemImage: "bell.badge.fill", tint: .indigo)
                        .accessibilityIdentifier("detail-follow-updates")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            TagFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                if detailTags.isEmpty {
                    DetailTagPill(text: "暂无标签")
                } else {
                    ForEach(detailTags, id: \.self) { tag in
                        Button {
                            NotificationCenter.default.post(name: .searchLibraryTag, object: tag)
                        } label: {
                            DetailTagPill(text: tag)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("搜索标签：\(tag)")
                        .accessibilityIdentifier("detail-tag-\(tag)")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("official-tags")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var compactHeatText: String {
        guard let heat = series.officialHeatText?.trimmingCharacters(in: .whitespacesAndNewlines), !heat.isEmpty else {
            return "暂无"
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
        ShelfState.resolve(personalRecord?.localShelfState)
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

    private var introSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("基本信息")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                if !series.intro.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isIntroExpanded.toggle()
                        }
                    } label: {
                        Label(isIntroExpanded ? "收起" : "展开", systemImage: isIntroExpanded ? "chevron.up" : "chevron.down")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(DetailTheme.accent)
                }
            }

            if series.intro.isEmpty {
                Text("暂无公开简介")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.58))
            } else {
                Text(series.intro)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(isIntroExpanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
                .overlay(.white.opacity(0.12))
        }
    }

    private func personalSection() -> some View {
        let seasonNumbers = availableSeasonNumbers
        let selection = seasonSelection(from: seasonNumbers)
        let episodeCount = seasons.first { $0.seasonNumber == selection.wrappedValue }?.episodeCount ?? 0

        return VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: "我的评分与点评", symbol: "number.circle")
                .foregroundStyle(.white)

            if let personalRecord {
                VStack(alignment: .leading, spacing: 8) {
                    Text("观看状态与季集")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.76))

                    VStack(spacing: 0) {
                        LabeledContent("观看状态") {
                            Picker("观看状态", selection: shelfStateBinding(for: personalRecord)) {
                                ForEach(ShelfState.allCases) { state in
                                    Text(state.title).tag(state.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("shelf-state-picker")
                        }
                        .frame(minHeight: 48)
                        Divider().overlay(.white.opacity(0.12))
                        Toggle("连载", isOn: isSerializingBinding)
                            .tint(DetailTheme.accent)
                            .frame(minHeight: 48)
                            .accessibilityIdentifier("serializing-toggle")
                            .disabled(completionStatus == .completed)
                        Divider().overlay(.white.opacity(0.12))
                        LabeledContent("完结状态") {
                            Picker("完结状态", selection: completionStatusBinding) {
                                ForEach(SeriesCompletionStatus.allCases) { status in
                                    Text(status.title).tag(status.rawValue)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("completion-status-picker")
                        }
                        .frame(minHeight: 48)

                        if !seasonNumbers.isEmpty {
                            Divider().overlay(.white.opacity(0.12))
                            LabeledContent("选择季数") {
                                Picker("选择季数", selection: selection) {
                                    ForEach(seasonNumbers, id: \.self) { number in
                                        Text("第\(number)季")
                                            .tag(number)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .accessibilityIdentifier("detail-season-selector")
                            }
                            .frame(minHeight: 48)
                            Divider().overlay(.white.opacity(0.12))
                            LabeledContent("本季集数") {
                                Text(episodeCount > 0 ? "\(episodeCount)集" : "待读取")
                                    .foregroundStyle(.white.opacity(0.84))
                                    .monospacedDigit()
                                    .accessibilityIdentifier("detail-season-episode-count")
                            }
                            .frame(minHeight: 44)
                        } else {
                            Divider().overlay(.white.opacity(0.12))
                            LabeledContent("季集资料") {
                                Text("尚未读取")
                                    .foregroundStyle(.white.opacity(0.64))
                            }
                            .frame(minHeight: 44)
                        }
                    }
                    .font(.body)
                    .foregroundStyle(.white)
                    .tint(.white)
                    .padding(.horizontal, AppLayout.pageInset)
                    .padding(.vertical, 4)
                    .background(DetailTheme.cell, in: RoundedRectangle(cornerRadius: 12))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("追更与预约")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.76))

                    VStack(spacing: 0) {
                        Toggle("追更", isOn: followUpdatesBinding(for: personalRecord))
                            .tint(DetailTheme.accent)
                            .frame(minHeight: 52)
                            .accessibilityIdentifier("follow-updates-toggle")
                            .disabled(completionStatus == .completed)
                        Divider().overlay(.white.opacity(0.12))
                        OptionalDatePickerRow(
                            date: nextSeasonDateBinding(for: personalRecord),
                            usesDarkAppearance: true,
                            nextSeasonNumber: (availableSeasonNumbers.last ?? 0) + 1,
                            dateUnknown: nextSeasonDateUnknownBinding(for: personalRecord)
                        )
                        .accessibilityIdentifier("next-season-date-picker")
                    }
                    .font(.body)
                    .foregroundStyle(.white)
                    .tint(.white)
                    .padding(.horizontal, AppLayout.pageInset)
                    .padding(.vertical, 4)
                    .background(DetailTheme.cell, in: RoundedRectangle(cornerRadius: 12))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("评分与点评")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.76))

                    RatingScorePicker(
                        initialRating: personalRecord.myRating,
                        usesDarkAppearance: true
                    ) { value in
                        commitPersonalRating(value, for: personalRecord)
                    }
                    let characters = CharacterRatings.decode(personalRecord.characterRatingsJSON).visibleCharacters
                    characterRatingsSection(characters, for: personalRecord)
                    Text("作品总评")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.76))
                    ReviewEditor(
                        initialText: personalRecord.review,
                        placeholder: "写下整部漫剧的感受",
                        accessibilityIdentifier: "personal-review-input",
                        usesDarkAppearance: true,
                        characters: mentionableCharacters(characters),
                        mentionSession: reviewMentions,
                        onCommit: { value in
                            commitPersonalReview(value, for: personalRecord)
                        }
                    )
                    .id("personal-review-input")
                }

                if let personalSaveError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(personalSaveError)
                        Button("重试保存") { flushPersonalChanges() }
                            .frame(minHeight: 44)
                    }
                    .font(.footnote)
                    .foregroundStyle(.white)
                }
            }
        }
    }

    private var detailTags: [String] {
        tagValues(series.tagsText)
    }

    private func copySeriesTitle() {
        UIPasteboard.general.string = series.title
        copySuccessTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) {
            copySuccessMessage = "已复制作品名称"
        }
        copySuccessTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.18)) {
                copySuccessMessage = nil
            }
        }
    }

    private var redFruitURL: URL? {
        if let source = series.sourceURL, let url = URL(string: source) {
            return url
        }
        return seasons
            .compactMap(\.sourceURL)
            .compactMap(URL.init(string:))
            .first
    }

    private func openRedFruitApp(_ url: URL) {
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { didOpenApp in
            guard !didOpenApp else { return }
            DispatchQueue.main.async {
                self.pendingBrowserFallbackURL = url
                self.notice = "红果尚未为这个链接提供应用内跳转，要在浏览器打开原始链接吗？"
            }
        }
    }

    private func ensurePersonalRecord() {
        guard personalRecord == nil else { return }
        modelContext.insert(PersonalRecord(sourceSeriesID: series.sourceSeriesID))
        savePersonalChanges()
    }

    private func shelfStateBinding(for personal: PersonalRecord) -> Binding<String> {
        Binding(
            get: { personal.localShelfState },
            set: { value in
                personal.localShelfState = value
                personal.viewingStatusChangedAt = .now
                personal.updatedAt = .now
                savePersonalChanges()
            }
        )
    }

    private func followUpdatesBinding(for personal: PersonalRecord) -> Binding<Bool> {
        Binding(
            get: { personal.followsUpdates && completionStatus != .completed },
            set: { value in
                let shouldFollow = value && completionStatus != .completed
                personal.followsUpdates = shouldFollow
                personal.followedAt = shouldFollow ? (personal.followedAt ?? .now) : nil
                personal.updatedAt = .now
                savePersonalChanges()
            }
        )
    }

    private var availableSeasonNumbers: [Int] {
        seasons.map(\.seasonNumber)
    }

    private func seasonSelection(from numbers: [Int]) -> Binding<Int> {
        Binding {
            if let selectedSeasonNumber, numbers.contains(selectedSeasonNumber) { return selectedSeasonNumber }
            if let current = personalRecord?.currentSeasonNumber, numbers.contains(current) { return current }
            return numbers.first ?? 1
        } set: { season in
            PerformanceDiagnostics.shared.action("选择第\(season)季", sampleNextFrame: true)
            selectedSeasonNumber = season
        }
    }

    private var isSerializingBinding: Binding<Bool> {
        Binding(
            get: { series.isSerializing },
            set: { value in
                series.isSerializing = value && completionStatus != .completed
                series.updatedAt = .now
                savePersonalChanges()
            }
        )
    }

    private func nextSeasonDateBinding(for personal: PersonalRecord) -> Binding<Date?> {
        Binding(
            get: { personal.nextSeasonDate },
            set: { value in
                personal.nextSeasonDate = value
                personal.nextSeasonDateUnknown = false
                personal.updatedAt = .now
                savePersonalChanges()
                updateAppointmentNotification(for: personal, date: value)
            }
        )
    }

    private func nextSeasonDateUnknownBinding(for personal: PersonalRecord) -> Binding<Bool> {
        Binding(
            get: { personal.nextSeasonDateUnknown == true },
            set: { value in
                personal.nextSeasonDateUnknown = value
                if value { personal.nextSeasonDate = nil }
                personal.updatedAt = .now
                savePersonalChanges()
                updateAppointmentNotification(for: personal, date: personal.nextSeasonDate)
            }
        )
    }

    private func updateAppointmentNotification(for personal: PersonalRecord, date: Date?) {
        let sourceID = personal.sourceSeriesID
        let descriptor = FetchDescriptor<UpdateNotificationRecord>(
            predicate: #Predicate<UpdateNotificationRecord> { record in
                record.sourceSeriesID == sourceID
            }
        )
        let existing = (try? modelContext.fetch(descriptor))?.first

        let isDateUnknown = personal.nextSeasonDateUnknown == true
        guard let date else {
            guard isDateUnknown else {
                if let existing { modelContext.delete(existing) }
                UpdateNotificationService.cancelAppointment(seriesID: sourceID)
                try? modelContext.saveAndNotifyCloudBackup()
                BackgroundMetadataRefresh.shared.reschedule()
                return
            }
            let notification = existing ?? UpdateNotificationRecord(
                sourceSeriesID: sourceID,
                title: series.title,
                scheduledAt: .distantFuture,
                isDateUnknown: true
            )
            if existing == nil { modelContext.insert(notification) }
            notification.title = series.title
            notification.scheduledAt = .distantFuture
            notification.isDateUnknown = true
            notification.isRead = false
            UpdateNotificationService.cancelAppointment(seriesID: sourceID)
            try? modelContext.saveAndNotifyCloudBackup()
            BackgroundMetadataRefresh.shared.reschedule()
            return
        }

        if let existing, Calendar.current.isDate(existing.scheduledAt, inSameDayAs: date) {
            return
        }

        let notification = existing ?? UpdateNotificationRecord(
            sourceSeriesID: personal.sourceSeriesID,
            title: series.title,
            scheduledAt: date
        )
        if existing == nil { modelContext.insert(notification) }
        notification.title = series.title
        notification.scheduledAt = date
        notification.isDateUnknown = false
        notification.isRead = false
        try? modelContext.saveAndNotifyCloudBackup()
        BackgroundMetadataRefresh.shared.reschedule()
        Task {
            await UpdateNotificationService.scheduleAppointment(
                seriesID: sourceID,
                title: series.title,
                date: date
            )
        }
    }

    private var completionStatusBinding: Binding<String> {
        Binding(
            get: { series.completionStatus ?? SeriesCompletionStatus.unknown.rawValue },
            set: { value in
                series.completionStatus = value
                if value == SeriesCompletionStatus.completed.rawValue {
                    series.isSerializing = false
                }
                if value == SeriesCompletionStatus.completed.rawValue, let personalRecord {
                    personalRecord.followsUpdates = false
                    personalRecord.followedAt = nil
                    personalRecord.updatedAt = .now
                }
                series.updatedAt = .now
                savePersonalChanges()
            }
        )
    }

    private func commitPersonalRating(_ value: Double?, for personal: PersonalRecord) {
        personal.myRating = value
        personal.updatedAt = .now
        savePersonalChanges()
    }

    private func characterRatingsSection(
        _ characters: [CharacterReview],
        for personal: PersonalRecord
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("角色评分与点评")
                    .font(.subheadline.weight(.semibold))
                Text("\(characters.count) 个")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.64))
                Spacer()
                Button {
                    revealedCharacterID = nil
                    addCharacter(to: personal)
                } label: {
                    Label("添加角色", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(DetailTheme.accent)
                .accessibilityIdentifier("add-character-review")
            }
            .foregroundStyle(.white)

            CharacterReviewReorderList(characters: characters, onMove: { order in
                saveCharacterOrder(order, for: personal)
            }) { character, isDragging, reorder in
                characterReviewRow(
                    character, personal: personal, characters: characters, isDragging: isDragging, reorder: reorder
                )
            } preview: { character in
                HStack(spacing: 4) {
                    CharacterIdentityAvatar(identity: character.identity)
                        .padding(.trailing, 4)
                    Text(character.name.isEmpty ? "未命名角色" : character.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    CharacterIdentityBadge(title: character.identity.isEmpty ? "选择身份" : character.identity)
                        .frame(maxWidth: 76, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                    characterReviewPreview(for: character)
                    Spacer(minLength: 0)
                    Text(character.rating.map { String(format: "%.1f", $0) } ?? "—")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                    Image(systemName: "line.3.horizontal")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.56))
                        .frame(width: 32, alignment: .trailing)
                }
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
            }
        }
    }

    private func characterReviewRow(
        _ character: CharacterReview,
        personal: PersonalRecord,
        characters: [CharacterReview],
        isDragging: Bool,
        reorder: ((CharacterRowReorderEvent) -> Void)?
    ) -> some View {
        let isExpanded = expandedCharacterID == character.id

        return VStack(alignment: .leading, spacing: 0) {
            CharacterReviewSwipeRow(
                isRevealed: Binding(
                    get: { revealedCharacterID == character.id },
                    set: { reveal in
                        if reveal {
                            revealedCharacterID = character.id
                        } else if revealedCharacterID == character.id {
                            revealedCharacterID = nil
                        }
                    }
                ),
                onReorder: reorder.map { action in
                    { event in
                        if case .began = event {
                            focusedCharacterField = nil
                            dismissCharacterKeyboard()
                            revealedCharacterID = nil
                        }
                        action(event)
                    }
                },
                onDelete: { characterIDToDelete = character.id }
            ) {
                HStack(spacing: 4) {
                    CharacterIdentityAvatar(identity: character.identity)
                        .padding(.trailing, 4)
                        .onTapGesture { toggleCharacterReview(character.id) }
                    characterNameField(for: character)
                    characterIdentityControl(for: character, personal: personal)
                    characterReviewPreview(for: character)
                        .onTapGesture { toggleCharacterReview(character.id) }
                    Spacer(minLength: 0)
                        .contentShape(Rectangle())
                        .onTapGesture { toggleCharacterReview(character.id) }
                    characterScoreEditor(for: character, personal: personal)
                    Button {
                        toggleCharacterReview(character.id)
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.56))
                            .frame(width: 32, height: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(character.name.isEmpty ? "未命名角色" : character.name)
                    .accessibilityHint("展开或收起角色点评")
                    .accessibilityValue(isExpanded ? "已展开" : "已收起")
                    .accessibilityIdentifier("character-summary-\(character.id)")
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background(DetailTheme.background)
            }
            .opacity(isDragging ? 0.001 : 1)
            .accessibilityHidden(isDragging)

            if isExpanded && !isDragging {
                ReviewEditor(
                    initialText: character.review,
                    placeholder: "写下这个角色的点评",
                    accessibilityIdentifier: "character-review-\(character.id)",
                    usesDarkAppearance: true,
                    minimumLines: 2,
                    characters: mentionableCharacters(characters),
                    mentionSession: reviewMentions,
                    onCommit: { value in
                        updateCharacter(character.id, personal: personal) {
                            $0.review = value
                        }
                    }
                )
                .padding(.top, 2)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func toggleCharacterReview(_ id: String) {
        focusedCharacterField = nil
        dismissCharacterKeyboard()
        if revealedCharacterID != nil {
            revealedCharacterID = nil
        } else {
            expandedCharacterID = expandedCharacterID == id ? nil : id
        }
    }

    @ViewBuilder
    private func characterReviewPreview(for character: CharacterReview) -> some View {
        let preview = character.review.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !preview.isEmpty {
            Text(preview)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
                .padding(.leading, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityIdentifier("character-review-preview-\(character.id)")
        }
    }

    @ViewBuilder
    private func characterNameField(for character: CharacterReview) -> some View {
        if characterNameDrafts[character.id] != nil {
            TextField("角色名称", text: characterNameBinding(for: character))
                .textFieldStyle(.plain)
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 72, maxWidth: 114, minHeight: 44)
                .layoutPriority(1)
                .focused($focusedCharacterField, equals: .name(character.id))
                .onAppear { focusedCharacterField = .name(character.id) }
                .submitLabel(.done)
                .onSubmit { focusedCharacterField = nil }
                .accessibilityIdentifier("character-name-\(character.id)")
        } else {
            Button {
                characterNameDrafts[character.id] = character.name
            } label: {
                Text(character.name.isEmpty ? "未命名角色" : character.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("编辑角色名称")
            .accessibilityIdentifier("edit-character-name-\(character.id)")
        }
    }

    private func characterScoreEditor(for character: CharacterReview, personal: PersonalRecord) -> some View {
        RatingScorePicker(
            initialRating: character.rating,
            usesDarkAppearance: true,
            accessibilityIdentifier: "character-rating-\(character.id)",
            isCompact: true
        ) { value in
            updateCharacter(character.id, personal: personal) { $0.rating = value }
        }
    }

    private func dismissCharacterKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    @ViewBuilder
    private func characterIdentityControl(
        for character: CharacterReview,
        personal: PersonalRecord
    ) -> some View {
        if characterIdentityDrafts[character.id] != nil {
            TextField("自定义", text: characterIdentityBinding(for: character))
                .textFieldStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(.white)
                .frame(width: 76)
                .frame(minHeight: 38)
                .focused($focusedCharacterField, equals: .identity(character.id))
                .onAppear { focusedCharacterField = .identity(character.id) }
                .onSubmit { focusedCharacterField = nil }
                .accessibilityIdentifier("character-custom-identity-\(character.id)")
        } else {
            Menu {
                ForEach(CharacterIdentityPreset.allCases.filter { $0 != .custom }) { preset in
                    Button(preset.title) {
                        updateCharacter(character.id, personal: personal) {
                            $0.identity = preset.title
                        }
                    }
                }
                Button("自定义身份") {
                    let isPreset = CharacterIdentityPreset.allCases.contains {
                        $0.title == character.identity
                    }
                    characterIdentityDrafts[character.id] = isPreset ? "" : character.identity
                }
            } label: {
                CharacterIdentityBadge(title: character.identity.isEmpty ? "选择身份" : character.identity)
                    .frame(maxWidth: 76, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(character.identity.isEmpty ? "选择身份" : character.identity)
            .accessibilityIdentifier("character-identity-\(character.id)")
        }
    }

    private func mentionableCharacters(_ characters: [CharacterReview]) -> [CharacterReview] {
        characters.map { character in
            var currentCharacter = character
            if let nameDraft = characterNameDrafts[character.id] {
                currentCharacter.name = nameDraft
            }
            if let identityDraft = characterIdentityDrafts[character.id] {
                currentCharacter.identity = identityDraft
            }
            return currentCharacter
        }
    }

    private func characterNameBinding(for character: CharacterReview) -> Binding<String> {
        Binding(
            get: { characterNameDrafts[character.id] ?? character.name },
            set: { characterNameDrafts[character.id] = $0 }
        )
    }

    private func characterIdentityBinding(for character: CharacterReview) -> Binding<String> {
        Binding(
            get: { characterIdentityDrafts[character.id] ?? character.identity },
            set: { characterIdentityDrafts[character.id] = $0 }
        )
    }

    private func commitCharacterDraft(_ field: CharacterEditorFocus, for personal: PersonalRecord?) {
        guard let personal else { return }
        switch field {
        case .name(let id):
            guard let value = characterNameDrafts.removeValue(forKey: id) else { return }
            updateCharacter(id, personal: personal) {
                $0.name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case .identity(let id):
            guard let value = characterIdentityDrafts.removeValue(forKey: id) else { return }
            updateCharacter(id, personal: personal) {
                $0.identity = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func commitCharacterDrafts(for personal: PersonalRecord?) {
        guard let personal else { return }
        for id in Array(characterNameDrafts.keys) {
            commitCharacterDraft(.name(id), for: personal)
        }
        for id in Array(characterIdentityDrafts.keys) {
            commitCharacterDraft(.identity(id), for: personal)
        }
    }

    private func addCharacter(to personal: PersonalRecord) {
        focusedCharacterField = nil
        dismissCharacterKeyboard()
        var ratings = CharacterRatings.decode(personal.characterRatingsJSON)
        ratings.migrateLegacyRolesIfNeeded()
        let character = CharacterReview(name: "", identity: "")
        ratings.characters.append(character)
        expandedCharacterID = character.id
        personal.characterRatingsJSON = ratings.encodedJSON
        personal.updatedAt = .now
        newlyAddedCharacterID = character.id
        savePersonalChanges()
    }

    private func saveCharacterOrder(_ ids: [String], for personal: PersonalRecord) {
        var ratings = CharacterRatings.decode(personal.characterRatingsJSON)
        ratings.migrateLegacyRolesIfNeeded()
        let current = ratings.characters
        let byID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard ids.count == current.count, Set(ids) == Set(byID.keys),
              ids != current.map(\.id) else { return }

        ratings.characters = ids.compactMap { byID[$0] }
        personal.characterRatingsJSON = ratings.encodedJSON
        personal.updatedAt = .now
        savePersonalChanges()
    }

    private func updateCharacter(
        _ id: String,
        personal: PersonalRecord,
        update: (inout CharacterReview) -> Void
    ) {
        var ratings = CharacterRatings.decode(personal.characterRatingsJSON)
        ratings.migrateLegacyRolesIfNeeded()
        guard let index = ratings.characters.firstIndex(where: { $0.id == id }) else { return }
        let previous = ratings.characters[index]
        update(&ratings.characters[index])
        guard ratings.characters[index] != previous else { return }
        personal.characterRatingsJSON = ratings.encodedJSON
        personal.updatedAt = .now
        savePersonalChanges()
    }

    private func deleteCharacter(_ id: String, from personal: PersonalRecord?) {
        guard let personal else { return }
        var ratings = CharacterRatings.decode(personal.characterRatingsJSON)
        ratings.migrateLegacyRolesIfNeeded()
        ratings.characters.removeAll { $0.id == id }
        personal.characterRatingsJSON = ratings.encodedJSON
        personal.updatedAt = .now
        if revealedCharacterID == id { revealedCharacterID = nil }
        if expandedCharacterID == id { expandedCharacterID = nil }
        characterNameDrafts.removeValue(forKey: id)
        characterIdentityDrafts.removeValue(forKey: id)
        savePersonalChanges()
    }

    private func commitPersonalReview(_ value: String, for personal: PersonalRecord) {
        personal.review = value
        personal.updatedAt = .now
        savePersonalChanges()
    }

    private func flushPersonalChanges() {
        if modelContext.hasChanges { savePersonalChanges() }
    }

    private func savePersonalChanges() {
        do {
            try modelContext.saveAndNotifyCloudBackup()
            personalSaveError = nil
        } catch {
            personalSaveError = "自动保存未完成，内容仍保留在当前页面，请重试。"
        }
    }

}

private enum DetailTheme {
    static let background = Color(red: 0.16, green: 0.19, blue: 0.24)
    static let cell = Color.white.opacity(0.11)
    static let accent = Color(red: 0.30, green: 0.58, blue: 0.96)
}

private final class ScreenshotSaveGate {
    var isBusy = false
}

private struct RelatedScreenshotSection: View {
    @Environment(\.modelContext) private var modelContext
    @State private var saveGate = ScreenshotSaveGate()

    let series: SeriesRecord
    let allowsFileAttachments: Bool

    @State private var isChoosingSource = false
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @State private var isShowingViewer = false
    @State private var viewerIndex = 0
    @State private var notice: String?
    @State private var isImporting = false
    @State private var screenshotAttachments: [RelatedScreenshotAttachment] = []
    @State private var areAttachmentsLoaded = false

    var body: some View {
        let attachments = screenshotAttachments
        VStack(alignment: .leading, spacing: 12) {
            header(hasAttachments: !attachments.isEmpty)
            content(attachments)
        }
        .accessibilityIdentifier("related-screenshot-section")
        .confirmationDialog("添加相关截图", isPresented: $isChoosingSource, titleVisibility: .visible) {
            Button("从相册选取图片、实况照片或视频") { isPickingPhotos = true }
            if allowsFileAttachments {
                Button("从文件选取") { isPickingFiles = true }
            }
        }
        .sheet(isPresented: $isPickingPhotos) {
            RelatedScreenshotPhotoPicker(selectionLimit: remainingFileSlots(in: attachments)) { providers in
                isPickingPhotos = false
                guard !providers.isEmpty else { return }
                startImport(providers, load: RelatedScreenshotImage.attachment(from:))
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $isPickingFiles) {
            BackupDocumentPicker(allowsMultipleSelection: true) { result in
                isPickingFiles = false
                switch result {
                case .success(let urls):
                    startImport(urls) { url in
                        try await Task.detached(priority: .userInitiated) {
                            try RelatedScreenshotAttachment.readFile(at: url)
                        }.value
                    }
                case .failure(let error):
                    if (error as? CocoaError)?.code != .userCancelled { notice = error.localizedDescription }
                }
            }
        }
        .sheet(isPresented: $isShowingViewer) {
            RelatedScreenshotViewer(
                attachments: screenshotAttachments,
                selectedIndex: $viewerIndex,
                onDelete: deleteScreenshot(at:)
            )
            .performancePage("相关截图｜\(series.title)")
        }
        .alert("相关截图", isPresented: noticeBinding) {
            Button("好", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
        .task {
            await loadScreenshotAttachments()
            guard !Task.isCancelled else { return }
            await backfillVideoPreviews()
        }
    }

    private func header(hasAttachments: Bool) -> some View {
        HStack {
            Text("相关截图")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
            Spacer()
            if hasAttachments {
                Button(action: chooseSource) {
                    Label("添加", systemImage: "photo.badge.plus")
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(DetailTheme.accent)
                .disabled(isImporting)
                .accessibilityIdentifier("related-screenshot-picker")
            }
        }
    }

    @ViewBuilder
    private func content(_ attachments: [RelatedScreenshotAttachment]) -> some View {
        if !areAttachmentsLoaded {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 84)
        } else if !attachments.isEmpty {
            RelatedScreenshotStrip(
                attachments: attachments,
                onSelect: { index in
                    PerformanceDiagnostics.shared.requestPage("打开截图或视频", destination: "相关截图｜\(series.title)")
                    viewerIndex = index
                    isShowingViewer = true
                },
                onMove: moveScreenshot
            )
            .frame(height: RelatedScreenshotStrip.height(for: attachments))
            .allowsHitTesting(!isImporting && !saveGate.isBusy)
        } else {
            Button(action: chooseSource) {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.plus")
                        .font(.title3)
                    Text("上传相关截图")
                        .font(.subheadline.weight(.medium))
                }
                .foregroundStyle(.white.opacity(0.78))
                .frame(maxWidth: .infinity, minHeight: 84)
                .background(DetailTheme.cell, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(isImporting)
            .accessibilityIdentifier("related-screenshot-picker")
        }
    }

    private var noticeBinding: Binding<Bool> {
        Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        )
    }

    private func chooseSource() {
        guard areAttachmentsLoaded, !saveGate.isBusy else { return }
        let attachments = screenshotAttachments
        if remainingFileSlots(in: attachments) <= 0 {
            notice = "每部作品最多添加 \(RelatedScreenshotImage.maximumCount) 个文件，实况照片按照片和配套视频两个文件计算。"
        } else if allowsFileAttachments {
            isChoosingSource = true
        } else {
            isPickingPhotos = true
        }
    }

    private func remainingFileSlots(in attachments: [RelatedScreenshotAttachment]) -> Int {
        max(0, RelatedScreenshotImage.maximumCount - attachments.reduce(0) { $0 + $1.fileCount })
    }

    private func startImport<Item>(
        _ items: [Item],
        load: @escaping @MainActor (Item) async throws -> RelatedScreenshotAttachment
    ) {
        guard !items.isEmpty, !isImporting else { return }
        isImporting = true
        Task { @MainActor in
            defer { isImporting = false }
            let existing = screenshotAttachments
            var availableSlots = remainingFileSlots(in: existing)
            var remainingSize = RelatedScreenshotAttachment.maximumFilesSize - existing.reduce(0) { $0 + $1.fileSize }
            var added: [RelatedScreenshotAttachment] = []
            var failure: String?
            for item in items {
                guard availableSlots > 0 else {
                    failure = failure ?? "已达到相关截图和文件的数量上限。"
                    break
                }
                do {
                    let loadedAttachment = try await load(item)
                    let attachment = await RelatedScreenshotImage.addingVideoThumbnail(to: loadedAttachment)
                    guard attachment.fileCount <= availableSlots else {
                        failure = failure ?? "已达到 100 个文件的数量上限。"
                        break
                    }
                    guard attachment.fileSize <= remainingSize else { throw RelatedScreenshotImageError.filesTooLarge }
                    added.append(attachment)
                    availableSlots -= attachment.fileCount
                    remainingSize -= attachment.fileSize
                } catch {
                    failure = failure ?? error.localizedDescription
                }
            }
            do {
                if !added.isEmpty { try await saveScreenshotOrder(screenshotAttachments + added) }
                if let failure {
                    notice = added.isEmpty ? failure : "已添加 \(added.count) 项。部分项目未导入：\(failure)"
                }
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func moveScreenshot(from index: Int, to destination: Int, expectedOrder: [RelatedScreenshotAttachment]) -> Bool {
        var images = screenshotAttachments
        guard !saveGate.isBusy,
              images.map(\.previewIdentity) == expectedOrder.map(\.previewIdentity),
              images.indices.contains(index), images.indices.contains(destination) else { return false }
        guard index != destination else { return true }
        let image = images.remove(at: index)
        images.insert(image, at: destination)
        saveGate.isBusy = true
        Task { @MainActor in
            defer { saveGate.isBusy = false }
            do {
                try await saveScreenshotOrder(images)
            } catch {
                notice = error.localizedDescription
            }
        }
        return true
    }

    private func saveScreenshotOrder(_ images: [RelatedScreenshotAttachment]) async throws {
        let archive = try await Task.detached(priority: .utility) {
            try RelatedScreenshotImage.archivedData(from: images)
        }.value
        let previousArchive = series.relatedScreenshotData
        series.relatedScreenshotData = archive
        do {
            try modelContext.saveAndNotifyCloudBackup()
            screenshotAttachments = images
            areAttachmentsLoaded = true
        } catch {
            series.relatedScreenshotData = previousArchive
            throw error
        }
    }

    private func loadScreenshotAttachments() async {
        let storedData = series.relatedScreenshotData
        let attachments = await Task.detached(priority: .userInitiated) {
            RelatedScreenshotImage.attachments(from: storedData)
        }.value
        guard !Task.isCancelled else { return }
        screenshotAttachments = attachments
        areAttachmentsLoaded = true
    }

    private func backfillVideoPreviews() async {
        let current = screenshotAttachments
        guard current.contains(where: {
            ($0.isVideo || $0.pairedVideo != nil)
                && ($0.previewData == nil || $0.durationSeconds == nil)
        }) else { return }
        var updated = current
        var didChange = false
        for index in updated.indices where
            (updated[index].isVideo || updated[index].pairedVideo != nil)
                && (updated[index].previewData == nil || updated[index].durationSeconds == nil) {
            let withPreview = await RelatedScreenshotImage.addingVideoThumbnail(to: updated[index])
            if withPreview.previewData != updated[index].previewData
                || withPreview.durationSeconds != updated[index].durationSeconds {
                updated[index] = withPreview
                didChange = true
            }
        }
        guard didChange, updated.map(\.previewIdentity) != current.map(\.previewIdentity) else { return }
        do {
            try await saveScreenshotOrder(updated)
        } catch {
            notice = error.localizedDescription
        }
    }

    private func deleteScreenshot(at index: Int) {
        var images = screenshotAttachments
        guard !saveGate.isBusy, images.indices.contains(index) else { return }
        images.remove(at: index)
        saveGate.isBusy = true
        Task { @MainActor in
            defer { saveGate.isBusy = false }
            do {
                try await saveScreenshotOrder(images)
                viewerIndex = min(viewerIndex, max(images.count - 1, 0))
                if images.isEmpty { isShowingViewer = false }
            } catch {
                notice = error.localizedDescription
            }
        }
    }
}

private struct RelatedScreenshotPhotoPicker: UIViewControllerRepresentable {
    let selectionLimit: Int
    let onSelection: ([NSItemProvider]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .livePhotos, .videos])
        configuration.selection = .ordered
        configuration.selectionLimit = max(1, selectionLimit)
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onSelection: ([NSItemProvider]) -> Void

        init(onSelection: @escaping ([NSItemProvider]) -> Void) {
            self.onSelection = onSelection
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onSelection(results.map(\.itemProvider))
        }
    }
}

private final class RelatedScreenshotStripLayout: UICollectionViewLayout {
    var itemSizes: [CGSize] = []
    var itemSpacing: CGFloat = 12
    private var attributes: [UICollectionViewLayoutAttributes] = []
    private var contentSize: CGSize = .zero

    override func prepare() {
        super.prepare()
        attributes.removeAll(keepingCapacity: true)
        var x: CGFloat = 0
        for (index, size) in itemSizes.enumerated() {
            let attribute = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            attribute.frame = CGRect(origin: CGPoint(x: x, y: 0), size: size)
            attributes.append(attribute)
            x += size.width + itemSpacing
        }
        if !itemSizes.isEmpty { x -= itemSpacing }
        contentSize = CGSize(width: x, height: collectionView?.bounds.height ?? 0)
    }

    override var collectionViewContentSize: CGSize { contentSize }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        attributes.filter { $0.frame.intersects(rect) }
            .map { $0.copy() as! UICollectionViewLayoutAttributes }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        attributes.indices.contains(indexPath.item)
            ? attributes[indexPath.item].copy() as? UICollectionViewLayoutAttributes
            : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != collectionView?.bounds.size
    }

    func update(itemSizes: [CGSize]) {
        self.itemSizes = itemSizes
        invalidateLayout()
    }
}

private struct RelatedScreenshotStrip: UIViewRepresentable {
    private static let thumbnailHeight: CGFloat = 144

    static func itemSize(for attachment: RelatedScreenshotAttachment) -> CGSize {
        let width = min(max(thumbnailHeight * attachment.displayAspectRatio, 72), 256)
        return CGSize(width: width, height: thumbnailHeight)
    }

    static func height(for attachments: [RelatedScreenshotAttachment]) -> CGFloat {
        thumbnailHeight
    }

    let attachments: [RelatedScreenshotAttachment]
    let onSelect: (Int) -> Void
    let onMove: (Int, Int, [RelatedScreenshotAttachment]) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = RelatedScreenshotStripLayout()
        layout.itemSpacing = 12
        layout.update(itemSizes: attachments.map(Self.itemSize(for:)))

        let collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collection.backgroundColor = .clear
        collection.contentInsetAdjustmentBehavior = .never
        collection.showsHorizontalScrollIndicator = false
        collection.register(ThumbnailCell.self, forCellWithReuseIdentifier: ThumbnailCell.reuseIdentifier)
        collection.dataSource = context.coordinator
        collection.delegate = context.coordinator
        collection.addGestureRecognizer(UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.reorder(_:))
        ))
        return collection
    }

    func updateUIView(_ collection: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let identities = attachments.map(\.previewIdentity)
        guard coordinator.previewIdentities != identities else { return }
        if coordinator.isMoving {
            collection.cancelInteractiveMovement()
            coordinator.isMoving = false
        }
        coordinator.attachments = attachments
        coordinator.previewIdentities = identities
        (collection.collectionViewLayout as? RelatedScreenshotStripLayout)?
            .update(itemSizes: attachments.map(Self.itemSize(for:)))
        collection.reloadData()
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        var parent: RelatedScreenshotStrip
        var attachments: [RelatedScreenshotAttachment]
        var previewIdentities: [String]
        var isMoving = false

        init(parent: RelatedScreenshotStrip) {
            self.parent = parent
            attachments = parent.attachments
            previewIdentities = parent.attachments.map(\.previewIdentity)
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            attachments.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: ThumbnailCell.reuseIdentifier, for: indexPath
            ) as! ThumbnailCell
            cell.configure(
                attachment: attachments[indexPath.item],
                index: indexPath.item,
                totalCount: attachments.count
            )
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: false)
            guard !isMoving else { return }
            parent.onSelect(indexPath.item)
        }

        func collectionView(_ collectionView: UICollectionView, canMoveItemAt indexPath: IndexPath) -> Bool {
            attachments.count > 1
        }

        func collectionView(_ collectionView: UICollectionView, moveItemAt source: IndexPath, to destination: IndexPath) {
            guard source != destination else { return }
            let previousOrder = attachments
            let attachment = attachments.remove(at: source.item)
            attachments.insert(attachment, at: destination.item)
            if !parent.onMove(source.item, destination.item, previousOrder) {
                attachments = previousOrder
                (collectionView.collectionViewLayout as? RelatedScreenshotStripLayout)?
                    .update(itemSizes: attachments.map(RelatedScreenshotStrip.itemSize(for:)))
                DispatchQueue.main.async { [weak collectionView] in collectionView?.reloadData() }
                return
            }
            previewIdentities = attachments.map(\.previewIdentity)
            (collectionView.collectionViewLayout as? RelatedScreenshotStripLayout)?
                .update(itemSizes: attachments.map(RelatedScreenshotStrip.itemSize(for:)))
            for indexPath in collectionView.indexPathsForVisibleItems {
                let cell = collectionView.cellForItem(at: indexPath) as? ThumbnailCell
                cell?.updateAccessibility(
                    index: indexPath.item,
                    attachment: attachments[indexPath.item],
                    totalCount: attachments.count
                )
            }
        }

        @objc func reorder(_ gesture: UILongPressGestureRecognizer) {
            guard let collection = gesture.view as? UICollectionView else { return }
            let location = gesture.location(in: collection)
            switch gesture.state {
            case .began:
                guard let indexPath = collection.indexPathForItem(at: location) else { return }
                isMoving = collection.beginInteractiveMovementForItem(at: indexPath)
                if isMoving {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            case .changed where isMoving:
                collection.updateInteractiveMovementTargetPosition(CGPoint(x: location.x, y: 1))
            case .ended where isMoving:
                isMoving = false
                collection.endInteractiveMovement()
            case .cancelled, .failed:
                guard isMoving else { return }
                isMoving = false
                collection.cancelInteractiveMovement()
            default:
                break
            }
        }
    }

    final class ThumbnailCell: UICollectionViewCell {
        static let reuseIdentifier = "related-screenshot"
        private let imageView = UIImageView()
        private let fileLabel = UILabel()
        private let durationLabel = UILabel()
        private let livePhotoIcon = UIImageView()
        private let livePhotoLabel = UILabel()
        private let livePhotoBadge = UIStackView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            imageView.contentMode = .scaleAspectFill
            imageView.backgroundColor = .clear
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = 12
            imageView.layer.borderWidth = 1 / UITraitCollection.current.displayScale
            imageView.layer.borderColor = UIColor(white: 1, alpha: 0.16).cgColor
            imageView.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
                imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
            fileLabel.font = .preferredFont(forTextStyle: .caption1)
            fileLabel.textColor = .white
            fileLabel.textAlignment = .center
            fileLabel.numberOfLines = 2
            fileLabel.lineBreakMode = .byTruncatingMiddle
            fileLabel.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(fileLabel)
            NSLayoutConstraint.activate([
                fileLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
                fileLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
                fileLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16)
            ])
            durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            durationLabel.textColor = .white
            durationLabel.textAlignment = .right
            durationLabel.backgroundColor = UIColor.black.withAlphaComponent(0.62)
            durationLabel.layer.cornerRadius = 5
            durationLabel.clipsToBounds = true
            durationLabel.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(durationLabel)
            NSLayoutConstraint.activate([
                durationLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -7),
                durationLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -7),
                durationLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 22)
            ])
            livePhotoIcon.image = UIImage(systemName: "livephoto")
            livePhotoIcon.tintColor = .white
            livePhotoIcon.contentMode = .scaleAspectFit
            livePhotoIcon.setContentHuggingPriority(.required, for: .horizontal)
            livePhotoIcon.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                livePhotoIcon.widthAnchor.constraint(equalToConstant: 13),
                livePhotoIcon.heightAnchor.constraint(equalToConstant: 13)
            ])
            livePhotoLabel.text = "Live"
            livePhotoLabel.font = .systemFont(ofSize: 11, weight: .semibold)
            livePhotoLabel.textColor = .white
            livePhotoLabel.setContentHuggingPriority(.required, for: .horizontal)
            livePhotoBadge.axis = .horizontal
            livePhotoBadge.alignment = .center
            livePhotoBadge.spacing = 4
            livePhotoBadge.isLayoutMarginsRelativeArrangement = true
            livePhotoBadge.layoutMargins = UIEdgeInsets(top: 0, left: 7, bottom: 0, right: 7)
            livePhotoBadge.backgroundColor = UIColor.black.withAlphaComponent(0.62)
            livePhotoBadge.layer.cornerRadius = 5
            livePhotoBadge.clipsToBounds = true
            livePhotoBadge.translatesAutoresizingMaskIntoConstraints = false
            livePhotoBadge.addArrangedSubview(livePhotoIcon)
            livePhotoBadge.addArrangedSubview(livePhotoLabel)
            contentView.addSubview(livePhotoBadge)
            NSLayoutConstraint.activate([
                livePhotoBadge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 7),
                livePhotoBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 7),
                livePhotoBadge.heightAnchor.constraint(equalToConstant: 24)
            ])
            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { nil }

        func configure(attachment: RelatedScreenshotAttachment, index: Int, totalCount: Int) {
            let thumbnail = RelatedScreenshotImage.image(from: attachment, maximumPixelSize: 560)
            let symbol = attachment.isVideo ? "play.rectangle.fill" : "doc"
            imageView.image = thumbnail ?? UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 32))
            imageView.contentMode = thumbnail == nil ? .center : .scaleAspectFill
            imageView.tintColor = .white
            fileLabel.text = !attachment.isVideo && attachment.pairedVideo == nil && thumbnail == nil
                ? attachment.filename : nil
            fileLabel.isHidden = fileLabel.text == nil
            durationLabel.text = attachment.isVideo
                ? RelatedScreenshotImage.durationText(for: attachment.durationSeconds)
                : nil
            durationLabel.isHidden = durationLabel.text == nil
            livePhotoBadge.isHidden = attachment.pairedVideo == nil
            updateAccessibility(index: index, attachment: attachment, totalCount: totalCount)
        }

        func updateAccessibility(index: Int, attachment: RelatedScreenshotAttachment, totalCount: Int) {
            accessibilityLabel = attachment.isVideo
                ? "播放相关视频 \(index + 1)，共 \(totalCount) 项"
                : "展开相关截图 \(index + 1)，共 \(totalCount) 项"
            accessibilityIdentifier = "related-screenshot-preview-\(index)"
        }
    }
}

private struct RelatedScreenshotViewer: View {
    @Environment(\.dismiss) private var dismiss

    let attachments: [RelatedScreenshotAttachment]
    @Binding var selectedIndex: Int
    let onDelete: (Int) -> Void
    @State private var fileURLs: [URL] = []
    @State private var stagedAttachment: RelatedScreenshotAttachment?
    @State private var fullResolutionPreview: UIImage?
    @State private var notice: String?
    @State private var videoPlayer: AVPlayer?

    private var selectedAttachment: RelatedScreenshotAttachment? {
        guard attachments.indices.contains(selectedIndex) else { return nil }
        return attachments[selectedIndex]
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $selectedIndex) {
                ForEach(attachments.indices, id: \.self) { index in
                    attachmentPage(attachments[index], visible: index == selectedIndex)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(16)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .automatic))
            .background(DetailTheme.background)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let attachment = selectedAttachment {
                        if stagedAttachment == attachment, !fileURLs.isEmpty {
                            ShareLink(items: fileURLs) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel("导出原始文件")
                        }
                        if RelatedScreenshotImage.canSaveToPhotos(attachment) {
                            Button { saveToPhotos(attachment) } label: {
                                Image(systemName: "square.and.arrow.down")
                            }
                            .accessibilityLabel("保存当前截图到相册")
                        }
                        Button(role: .destructive) {
                            onDelete(selectedIndex)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("删除当前截图")
                    }
                }
            }
        }
        .task(id: selectedAttachment?.previewIdentity) {
            videoPlayer?.pause()
            videoPlayer = nil
            removeStagedFiles()
            fullResolutionPreview = nil
            guard let attachment = selectedAttachment else { return }
            if !attachment.isVideo {
                let image = await Task.detached(priority: .userInitiated) {
                    RelatedScreenshotImage.fullResolutionImage(from: attachment)
                }.value
                guard !Task.isCancelled else { return }
                fullResolutionPreview = image
            }
            guard attachment.filename != nil else { return }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                let urls = try await Task.detached(priority: .userInitiated) {
                    try attachment.stage(in: directory)
                }.value
                try Task.checkCancellation()
                stagedAttachment = attachment
                fileURLs = urls
                if attachment.isVideo, let url = urls.first {
                    configureAudioSession()
                    let player = AVPlayer(url: url)
                    player.isMuted = false
                    player.volume = 1
                    videoPlayer = player
                }
            } catch {
                try? FileManager.default.removeItem(at: directory)
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
        .onDisappear {
            videoPlayer?.pause()
            videoPlayer = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            removeStagedFiles()
        }
        .alert("相关截图", isPresented: Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        )) {
            Button("好", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private func attachmentPage(_ attachment: RelatedScreenshotAttachment, visible: Bool) -> some View {
        Group {
            if !visible {
                Color.clear
            } else {
                VStack(spacing: 14) {
                    Group {
                        if stagedAttachment == attachment, attachment.isVideo, videoPlayer != nil {
                            VideoPlayer(player: videoPlayer)
                                .accessibilityLabel("播放相关视频")
                        } else if stagedAttachment == attachment, attachment.pairedVideo != nil, fileURLs.count == 2 {
                            RelatedLivePhotoPreview(
                                fileURLs: fileURLs,
                                placeholder: fullResolutionPreview ?? RelatedScreenshotImage.image(from: attachment)
                            )
                                .id(fileURLs)
                        } else if let image = fullResolutionPreview ?? RelatedScreenshotImage.image(from: attachment) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                        } else {
                            VStack(spacing: 14) {
                                Image(systemName: "doc")
                                    .font(.system(size: 42))
                                Text(attachment.filename ?? "相关文件")
                                    .multilineTextAlignment(.center)
                            }
                            .foregroundStyle(.white)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                }
            }
        }
    }

    private func removeStagedFiles() {
        if let directory = fileURLs.first?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: directory)
        }
        fileURLs = []
        stagedAttachment = nil
    }

    private func saveToPhotos(_ attachment: RelatedScreenshotAttachment) {
        Task { @MainActor in
            do {
                try await RelatedScreenshotImage.saveToPhotos(attachment)
                notice = "已保存到设备相册。"
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            notice = "视频声音初始化失败：\(error.localizedDescription)"
        }
    }
}

private struct RelatedLivePhotoPreview: UIViewRepresentable {
    let fileURLs: [URL]
    let placeholder: UIImage?

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        let preview = PHLivePhotoView()
        preview.contentMode = .scaleAspectFit
        let still = UIImageView(image: placeholder)
        still.contentMode = .scaleAspectFit
        for view in [still as UIView, preview] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        PHLivePhoto.request(withResourceFileURLs: fileURLs, placeholderImage: placeholder, targetSize: .zero, contentMode: .aspectFit) { [weak preview, weak still] photo, info in
            guard let photo, info[PHLivePhotoInfoIsDegradedKey] as? Bool != true else { return }
            DispatchQueue.main.async {
                still?.isHidden = true
                preview?.livePhoto = photo
                preview?.startPlayback(with: .full)
            }
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct InteractiveBackGestureEnabler: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ProbeView { ProbeView() }

    func updateUIView(_ view: ProbeView, context: Context) {
        let coordinator = context.coordinator
        DispatchQueue.main.async { [weak coordinator] in
            var controller = view.next as? UIViewController
            while let current = controller, current.navigationController == nil {
                controller = current.parent
            }
            guard let navigationController = controller?.navigationController else { return }
            navigationController.interactivePopGestureRecognizer?.isEnabled = true
            navigationController.interactivePopGestureRecognizer?.delegate = nil
            coordinator?.observe(navigationController.interactivePopGestureRecognizer)
        }
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: Coordinator) {
        coordinator.observe(nil)
    }

    final class ProbeView: UIView {}

    @MainActor
    final class Coordinator: NSObject {
        private weak var recognizer: UIGestureRecognizer?

        func observe(_ newRecognizer: UIGestureRecognizer?) {
            guard newRecognizer !== recognizer else { return }
            recognizer?.removeTarget(self, action: #selector(didSwipeBack(_:)))
            recognizer = newRecognizer
            newRecognizer?.addTarget(self, action: #selector(didSwipeBack(_:)))
        }

        @objc private func didSwipeBack(_ recognizer: UIGestureRecognizer) {
            switch recognizer.state {
            case .began:
                PerformanceDiagnostics.shared.requestPage("边缘滑动返回")
            case .failed, .cancelled:
                PerformanceDiagnostics.shared.cancelBackGesture()
            default:
                break
            }
        }
    }
}

private struct DetailPill: View {
    let text: String
    let systemImage: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
            Text(text)
        }
            .accessibilityElement(children: .combine)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(tint.opacity(0.16))
            .clipShape(Capsule())
    }
}

private struct DetailTagPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.80))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

private struct EpisodeProgressControl: View {
    @Environment(\.modelContext) private var modelContext

    let series: SeriesRecord
    let season: SeasonRecord
    var usesDarkAppearance = false

    @Query
    private var allEpisodes: [EpisodeRecord]

    @Query
    private var personalRecords: [PersonalRecord]

    init(series: SeriesRecord, season: SeasonRecord, usesDarkAppearance: Bool = false) {
        self.series = series
        self.season = season
        self.usesDarkAppearance = usesDarkAppearance

        let sourceSeriesID = series.sourceSeriesID
        let seasonNumber = season.seasonNumber
        _allEpisodes = Query(
            filter: #Predicate<EpisodeRecord> { episode in
                episode.sourceSeriesID == sourceSeriesID
                    && episode.seasonNumber == seasonNumber
            },
            sort: \EpisodeRecord.episodeNumber
        )
        _personalRecords = Query(
            filter: #Predicate<PersonalRecord> { personal in
                personal.sourceSeriesID == sourceSeriesID
            }
        )
    }

    private var totalEpisodeCount: Int {
        max(season.episodeCount, allEpisodes.map(\.episodeNumber).max() ?? 0)
    }

    private var watchedCount: Int {
        allEpisodes.filter(\.isWatched).count
    }

    private var personalRecord: PersonalRecord? {
        personalRecords.first { $0.sourceSeriesID == series.sourceSeriesID }
    }

    private var currentEpisodeNumber: Int {
        guard personalRecord?.currentSeasonNumber == season.seasonNumber else { return 0 }
        return personalRecord?.currentEpisodeNumber ?? 0
    }

    private var currentEpisodeTextBinding: Binding<String> {
        Binding(
            get: { currentEpisodeNumber == 0 ? "" : String(currentEpisodeNumber) },
            set: { value in
                let digits = value.filter { $0.isASCII && $0.isNumber }
                guard !digits.isEmpty else {
                    setCurrentEpisode(0)
                    return
                }
                if let episode = Int(digits) {
                    setCurrentEpisode(episode)
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("第\(season.seasonNumber)季")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(primaryText)
                Spacer()
                Text(EpisodeProgressSupport.summary(
                    watchedCount: watchedCount,
                    totalEpisodeCount: totalEpisodeCount
                ))
                .font(.subheadline)
                .foregroundStyle(secondaryText)
            }

            HStack(spacing: 8) {
                Text("当前看到")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(primaryText)

                TextField("未开始", text: currentEpisodeTextBinding)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(primaryText)
                    .frame(width: 64, height: 40)
                    .background(usesDarkAppearance ? DetailTheme.cell : Color(uiColor: .tertiarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityIdentifier("episode-progress-input")

                Text("/ \(totalEpisodeCount) 集")
                    .font(.subheadline)
                    .foregroundStyle(secondaryText)

                Spacer(minLength: 0)
            }
            .disabled(totalEpisodeCount == 0)
            .accessibilityLabel("当前观看进度")
            .accessibilityValue(currentEpisodeNumber == 0 ? "未开始" : "第\(currentEpisodeNumber)集")
        }
    }

    private var primaryText: Color {
        usesDarkAppearance ? .white : .primary
    }

    private var secondaryText: Color {
        usesDarkAppearance ? .white.opacity(0.62) : .secondary
    }

    private func setCurrentEpisode(_ value: Int) {
        guard let number = EpisodeProgressSupport.selectedEpisode(
            value,
            totalEpisodeCount: totalEpisodeCount
        ) else {
            if let personalRecord, personalRecord.currentSeasonNumber == season.seasonNumber {
                personalRecord.currentEpisodeNumber = nil
                if personalRecord.localShelfState != "dropped" {
                    personalRecord.localShelfState = watchedCount >= totalEpisodeCount && totalEpisodeCount > 0
                        ? "finished"
                        : watchedCount > 0 ? "watching" : "unstarted"
                }
                personalRecord.updatedAt = .now
            }
            try? modelContext.saveAndNotifyCloudBackup()
            return
        }

        let episode = allEpisodes.first { $0.episodeNumber == number } ?? EpisodeRecord(
            sourceVid: "\(series.sourceSeriesID)#s\(season.seasonNumber)#e\(number)",
            sourceSeriesID: series.sourceSeriesID,
            seasonNumber: season.seasonNumber,
            episodeNumber: number
        )
        if !allEpisodes.contains(where: { $0.sourceVid == episode.sourceVid }) {
            modelContext.insert(episode)
        }
        let wasWatched = episode.isWatched
        episode.isWatched = true
        episode.watchedAt = episode.watchedAt ?? .now

        let personal = personalRecord ?? makePersonalRecord()
        personal.currentSeasonNumber = season.seasonNumber
        personal.currentEpisodeNumber = number
        let watchedAfter = watchedCount + (wasWatched ? 0 : 1)
        if personal.localShelfState != "dropped" {
            personal.localShelfState = watchedAfter >= totalEpisodeCount ? "finished" : "watching"
        }
        personal.updatedAt = .now
        season.updatedAt = .now
        try? modelContext.saveAndNotifyCloudBackup()
    }

    private func makePersonalRecord() -> PersonalRecord {
        let record = PersonalRecord(sourceSeriesID: series.sourceSeriesID)
        modelContext.insert(record)
        return record
    }
}

private struct EditSeriesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let series: SeriesRecord

    @State private var title: String
    @State private var sourceURL: String
    @State private var coverURL: String
    @State private var tagsText: String
    @State private var intro: String
    @State private var completionStatus: String
    @State private var isSerializing: Bool

    init(series: SeriesRecord) {
        self.series = series
        _title = State(initialValue: series.title)
        _sourceURL = State(initialValue: series.sourceURL ?? "")
        _coverURL = State(initialValue: series.coverURL ?? "")
        _tagsText = State(initialValue: series.tagsText)
        _intro = State(initialValue: series.intro)
        _completionStatus = State(initialValue: series.completionStatus ?? SeriesCompletionStatus.unknown.rawValue)
        _isSerializing = State(initialValue: series.isSerializing)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("作品资料") {
                    TextField("作品名称", text: $title)
                    TextField("红果链接", text: $sourceURL, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("封面图片链接", text: $coverURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("标签", text: $tagsText, axis: .vertical)
                        .lineLimit(1...3)
                    TextField("简介", text: $intro, axis: .vertical)
                        .lineLimit(4...10)
                    Picker("完结状态", selection: $completionStatus) {
                        ForEach(SeriesCompletionStatus.allCases) { status in
                            Text(status.title).tag(status.rawValue)
                        }
                    }
                    Toggle("连载", isOn: $isSerializing)
                        .disabled(completionStatus == SeriesCompletionStatus.completed.rawValue)
                }
            }
            .navigationTitle("编辑作品")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: completionStatus) { _, value in
                if value == SeriesCompletionStatus.completed.rawValue { isSerializing = false }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        series.title = TitleNormalizer.normalize(title) ?? title.trimmingCharacters(in: .whitespacesAndNewlines)
                        series.sourceURL = URLExtractor.firstURL(in: sourceURL)?.absoluteString ?? sourceURL.nilIfBlank
                        series.coverURL = coverURL.nilIfBlank
                        series.tagsText = tagsText.trimmingCharacters(in: .whitespacesAndNewlines)
                        series.intro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
                        series.completionStatus = completionStatus
                        series.isSerializing = completionStatus != SeriesCompletionStatus.completed.rawValue
                            && isSerializing
                        series.updatedAt = .now
                        if completionStatus == SeriesCompletionStatus.completed.rawValue {
                            let sourceID = series.sourceSeriesID
                            let personalDescriptor = FetchDescriptor<PersonalRecord>(
                                predicate: #Predicate<PersonalRecord> { $0.sourceSeriesID == sourceID }
                            )
                            if let personal = (try? modelContext.fetch(personalDescriptor))?.first {
                                personal.followsUpdates = false
                                personal.followedAt = nil
                                personal.updatedAt = .now
                            }
                        }
                        try? modelContext.saveAndNotifyCloudBackup()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

struct SeasonDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    let series: SeriesRecord
    let season: SeasonRecord

    @Query(sort: \EpisodeRecord.episodeNumber)
    private var allEpisodes: [EpisodeRecord]

    @Query private var personalRecords: [PersonalRecord]
    @State private var reviewMentions = ReviewMentionSession()
    @State private var isShowingAddEpisode = false
    @State private var isShowingEdit = false
    @State private var notice: String?
    @State private var seasonSaveTask: Task<Void, Never>?
    @State private var seasonSaveError: String?

    init(series: SeriesRecord, season: SeasonRecord) {
        self.series = series
        self.season = season

        let sourceSeriesID = series.sourceSeriesID
        let seasonNumber = season.seasonNumber
        _allEpisodes = Query(
            filter: #Predicate<EpisodeRecord> { episode in
                episode.sourceSeriesID == sourceSeriesID
                    && episode.seasonNumber == seasonNumber
            },
            sort: \EpisodeRecord.episodeNumber
        )
        _personalRecords = Query(
            filter: #Predicate<PersonalRecord> { personal in
                personal.sourceSeriesID == sourceSeriesID
            }
        )
    }

    private var episodes: [EpisodeRecord] {
        allEpisodes
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(season.title.isEmpty ? "第\(season.seasonNumber)季" : season.title)
                        .font(.title2.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(episodes.filter(\.isWatched).count)/\(max(season.episodeCount, episodes.map(\.episodeNumber).max() ?? episodes.count)) 集已看")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if let sourceURL = season.sourceURL ?? series.sourceURL,
                       let url = URL(string: sourceURL) {
                        Button {
                            openURL(url)
                        } label: {
                            Label("打开本季链接", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.bordered)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle(title: "观看进度", symbol: "bookmark")
                    EpisodeProgressControl(series: series, season: season)
                    Button {
                        isShowingAddEpisode = true
                    } label: {
                        Label("补录一集链接", systemImage: "link.badge.plus")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(AppLayout.pageInset)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                seasonRatingSection()

                if !episodes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(title: "已录入集资料", symbol: "list.number")
                        Text("已录入 \(episodes.count) 集资料，页面不展开逐集列表。需要记录当前位置时，在上方输入当前集数即可。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(AppLayout.pageInset)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .background(InteractiveBackGestureEnabler())
        .reviewMentionSuggestions(reviewMentions)
        .navigationTitle("第\(season.seasonNumber)季")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingEdit = true
                    } label: {
                        Label("编辑本季", systemImage: "pencil")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(
                            #selector(UIResponder.resignFirstResponder),
                            to: nil,
                            from: nil,
                            for: nil
                        )
                    }
                    .accessibilityIdentifier("season-keyboard-done")
                }
            }
            .sheet(isPresented: $isShowingEdit) {
                EditSeasonView(season: season)
            }
            .sheet(isPresented: $isShowingAddEpisode) {
                AddEpisodeView(
                    seriesID: series.sourceSeriesID,
                    seasonNumber: season.seasonNumber,
                    suggestedNumber: (episodes.map(\.episodeNumber).max() ?? season.episodeCount) + 1
                )
            }
            .alert("提示", isPresented: Binding(
                get: { notice != nil },
                set: { if !$0 { notice = nil } }
            )) {
                Button("好", role: .cancel) { notice = nil }
            } message: {
                Text(notice ?? "")
            }
            .onDisappear { flushSeasonChanges() }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { flushSeasonChanges() }
            }
    }

    private func seasonRatingSection() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "本季评分与点评", symbol: "number.circle")
            RatingScorePicker(initialRating: season.myRating) { value in
                season.myRating = value
                season.updatedAt = .now
                scheduleSeasonSave()
            }
            ReviewEditor(
                initialText: season.review,
                placeholder: "写下这一季的感受",
                accessibilityIdentifier: "season-review-input",
                characters: CharacterRatings.decode(personalRecords.first?.characterRatingsJSON).visibleCharacters,
                mentionSession: reviewMentions,
                onCommit: { value in
                    season.review = value
                    season.updatedAt = .now
                    scheduleSeasonSave()
                }
            )

            if let seasonSaveError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(seasonSaveError)
                    Button("重试保存") { flushSeasonChanges() }
                }
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
    }

    private func scheduleSeasonSave() {
        seasonSaveTask?.cancel()
        seasonSaveTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            saveSeasonChanges()
        }
    }

    private func flushSeasonChanges() {
        seasonSaveTask?.cancel()
        seasonSaveTask = nil
        if modelContext.hasChanges { saveSeasonChanges() }
    }

    private func saveSeasonChanges() {
        seasonSaveTask?.cancel()
        seasonSaveTask = nil
        do {
            try modelContext.saveAndNotifyCloudBackup()
            seasonSaveError = nil
        } catch {
            seasonSaveError = "自动保存未完成，请重试。"
        }
    }
}

private struct AddEpisodeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let seriesID: String
    let seasonNumber: Int
    let suggestedNumber: Int

    @State private var episodeNumber: Int
    @State private var title = ""
    @State private var webURL = ""
    @State private var errorMessage: String?

    init(seriesID: String, seasonNumber: Int, suggestedNumber: Int) {
        self.seriesID = seriesID
        self.seasonNumber = seasonNumber
        self.suggestedNumber = suggestedNumber
        _episodeNumber = State(initialValue: max(1, suggestedNumber))
    }

    var body: some View {
        NavigationStack {
            Form {
                Stepper("第\(episodeNumber)集", value: $episodeNumber, in: 1...99999)
                TextField("集标题（可选）", text: $title, axis: .vertical)
                    .lineLimit(1...3)
                TextField("本集链接（可选）", text: $webURL, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
            }
            .navigationTitle("补录一集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
            .alert("无法保存", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func save() {
        do {
            let existing = try modelContext.fetch(FetchDescriptor<EpisodeRecord>())
            guard !existing.contains(where: {
                $0.sourceSeriesID == seriesID
                    && $0.seasonNumber == seasonNumber
                    && $0.episodeNumber == episodeNumber
            }) else {
                errorMessage = "这一集已经存在。"
                return
            }

            modelContext.insert(EpisodeRecord(
                sourceVid: UUID().uuidString,
                sourceSeriesID: seriesID,
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                webURL: URLExtractor.firstURL(in: webURL)?.absoluteString
            ))
            if let season = try modelContext.fetch(FetchDescriptor<SeasonRecord>()).first(where: {
                $0.sourceSeriesID == seriesID && $0.seasonNumber == seasonNumber
            }) {
                season.episodeCount = max(season.episodeCount, episodeNumber)
                season.updatedAt = .now
            }
            try modelContext.saveAndNotifyCloudBackup()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct EditSeasonView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let season: SeasonRecord

    @State private var title: String
    @State private var episodeCount: Int
    @State private var sourceURL: String

    init(season: SeasonRecord) {
        self.season = season
        _title = State(initialValue: season.title)
        _episodeCount = State(initialValue: season.episodeCount)
        _sourceURL = State(initialValue: season.sourceURL ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("季标题", text: $title, axis: .vertical)
                    .lineLimit(1...3)
                Stepper("预计 \(episodeCount) 集", value: $episodeCount, in: 0...9999)
                TextField("本季观看链接", text: $sourceURL, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
            }
            .navigationTitle("编辑第\(season.seasonNumber)季")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        season.title = title.nilIfBlank ?? "第\(season.seasonNumber)季"
                        season.episodeCount = episodeCount
                        season.sourceURL = URLExtractor.firstURL(in: sourceURL)?.absoluteString ?? sourceURL.nilIfBlank
                        season.updatedAt = .now
                        try? modelContext.saveAndNotifyCloudBackup()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

private struct MetricLabel: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SectionTitle: View {
    let title: String
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.headline)
    }
}

private struct ReviewEditor: View {
    let initialText: String
    let placeholder: String
    let accessibilityIdentifier: String
    var usesDarkAppearance = false
    var minimumLines = 5
    let characters: [CharacterReview]
    let mentionSession: ReviewMentionSession
    let onCommit: (String) -> Void

    @State private var openedCharacter: CharacterReview?
    @State private var isEditing = false
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ReviewTextView(
            initialText: initialText,
            usesDarkAppearance: usesDarkAppearance,
            accessibilityIdentifier: accessibilityIdentifier,
            minimumLines: minimumLines,
            characters: characters,
            mentionSession: mentionSession,
            contentHeight: $contentHeight,
            onEditingChanged: { editing in
                isEditing = editing
            },
            onCommit: onCommit,
            onOpenMention: { openedCharacter = $0 }
        )
        .overlay(alignment: .topLeading) {
            if initialText.isEmpty && !isEditing {
                Text(placeholder)
                    .font(.system(.body, design: .rounded))
                    .foregroundStyle(usesDarkAppearance ? Color.white.opacity(0.92) : Color.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 13)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .background(usesDarkAppearance ? Color.white.opacity(0.12) : Color(uiColor: .tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(usesDarkAppearance ? Color.white.opacity(0.28) : Color(uiColor: .separator), lineWidth: 0.5)
        }
        .alert(
            openedCharacter?.name ?? "",
            isPresented: Binding(
                get: { openedCharacter != nil },
                set: { if !$0 { openedCharacter = nil } }
            ),
            presenting: openedCharacter
        ) { _ in
            Button("关闭", role: .cancel) {}
        } message: { character in
            let identity = character.identity.isEmpty ? "未设置身份" : character.identity
            let rating = character.rating.map { String(format: "%.1f 分", $0) } ?? "未评分"
            Text("\(identity) · \(rating)")
        }
    }
}

private struct ReviewTextView: UIViewRepresentable {
    let initialText: String
    let usesDarkAppearance: Bool
    let accessibilityIdentifier: String
    let minimumLines: Int
    let characters: [CharacterReview]
    let mentionSession: ReviewMentionSession
    @Binding var contentHeight: CGFloat
    let onEditingChanged: (Bool) -> Void
    let onCommit: (String) -> Void
    let onOpenMention: (CharacterReview) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
        textView.text = initialText
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = usesDarkAppearance ? .white : .label
        textView.tintColor = UIColor(DetailTheme.accent)
        textView.linkTextAttributes = [.foregroundColor: usesDarkAppearance ? UIColor(DetailTheme.accent) : UIColor.link]
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.alwaysBounceVertical = false
        textView.keyboardDismissMode = .interactive
        textView.keyboardAppearance = usesDarkAppearance ? .dark : .default
        // Keep the system Return key in its normal newline mode for the review.
        textView.keyboardType = .default
        textView.returnKeyType = .default
        textView.enablesReturnKeyAutomatically = false
        textView.accessibilityIdentifier = accessibilityIdentifier
        context.coordinator.textView = textView
        context.coordinator.installMentionTap(on: textView)
        context.coordinator.updateLinkStyling(in: textView)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.textView = textView
        if !textView.isFirstResponder, textView.text != initialText {
            textView.text = initialText
            context.coordinator.lastCommittedText = initialText
        }
        context.coordinator.updateLinkStyling(in: textView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let measuredHeight = contentHeight > 0
            ? contentHeight
            : uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let lineHeight = uiView.font?.lineHeight ?? 20
        let minimumHeight = lineHeight * CGFloat(minimumLines) + uiView.textContainerInset.top + uiView.textContainerInset.bottom
        return CGSize(width: width, height: max(measuredHeight, minimumHeight))
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: ReviewTextView
        weak var textView: UITextView?
        var lastCommittedText: String
        private var keyboardObserver: NSObjectProtocol?
        private var keyboardFrameInScreen: CGRect?
        private var hasScheduledCaretScroll = false
        private var lastStyledText: String?
        private var lastStyledCharacters: [CharacterReview] = []
        private var tappedMentionID: String?

        init(_ parent: ReviewTextView) {
            self.parent = parent
            lastCommittedText = parent.initialText
            super.init()
            keyboardObserver = NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self, let textView = self.textView, textView.isFirstResponder else { return }
                self.keyboardFrameInScreen = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                self.scheduleCaretScroll(textView, animated: true)
            }
        }

        deinit {
            if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            PerformanceDiagnostics.shared.action("开始输入评价", sampleNextFrame: true)
            parent.onEditingChanged(true)
            scrollCaretIntoView(textView, animated: true)
            updateMentionSuggestions(in: textView)
        }

        func textViewDidChange(_ textView: UITextView) {
            let diagnosticStart = PerformanceDiagnostics.shared.workStarted()
            updateLinkStyling(in: textView)
            updateMentionSuggestions(in: textView)
            textView.invalidateIntrinsicContentSize()
            let width = max(textView.bounds.width, 1)
            let measuredHeight = textView.sizeThatFits(
                CGSize(width: width, height: .greatestFiniteMagnitude)
            ).height
            if abs(parent.contentHeight - measuredHeight) > 0.5 {
                parent.contentHeight = measuredHeight
            }
            scheduleCaretScroll(textView, animated: false)
            PerformanceDiagnostics.shared.workFinished("计算评价输入框高度", start: diagnosticStart)
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            let action = text == "\n" ? "评价换行" : text.isEmpty && range.length > 0 ? "评价删除文字" : "评价输入"
            PerformanceDiagnostics.shared.action(action, sampleNextFrame: true, minimumInterval: 0.4)
            return true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            PerformanceDiagnostics.shared.action("结束输入评价", sampleNextFrame: true)
            parent.onEditingChanged(false)
            parent.mentionSession.hide(editorID: parent.accessibilityIdentifier)
            guard lastCommittedText != textView.text else { return }
            lastCommittedText = textView.text
            parent.onCommit(textView.text)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard textView.isFirstResponder else { return }
            updateMentionSuggestions(in: textView)
            scheduleCaretScroll(textView, animated: false)
        }

        private func scheduleCaretScroll(_ textView: UITextView, animated: Bool) {
            guard !hasScheduledCaretScroll else { return }
            hasScheduledCaretScroll = true
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self else { return }
                self.hasScheduledCaretScroll = false
                guard let textView, textView.isFirstResponder else { return }
                self.scrollCaretIntoView(textView, animated: animated)
            }
        }

        private func mentionQuery(in textView: UITextView) -> ReviewMentionText.Query? {
            guard textView.isFirstResponder, textView.markedTextRange == nil else { return nil }
            return ReviewMentionText.query(
                in: textView.text,
                selection: textView.selectedRange,
                characters: parent.characters
            )
        }

        private func updateMentionSuggestions(in textView: UITextView) {
            guard let query = mentionQuery(in: textView) else {
                parent.mentionSession.hide(editorID: parent.accessibilityIdentifier)
                return
            }
            parent.mentionSession.show(query.matches, editorID: parent.accessibilityIdentifier) { [weak self, weak textView] character in
                guard let self, let textView else { return }
                self.insertMention(character, in: textView)
            }
        }

        private func insertMention(_ character: CharacterReview, in textView: UITextView) {
            guard let query = mentionQuery(in: textView),
                  query.matches.contains(where: { $0.id == character.id }),
                  let start = textView.position(from: textView.beginningOfDocument, offset: query.range.location),
                  let end = textView.position(from: start, offset: query.range.length),
                  let range = textView.textRange(from: start, to: end) else { return }
            textView.selectedTextRange = range
            textView.insertText("@\(character.name) ")
        }

        func updateLinkStyling(in textView: UITextView) {
            guard textView.markedTextRange == nil,
                  lastStyledText != textView.text || lastStyledCharacters != parent.characters else { return }
            lastStyledText = textView.text
            lastStyledCharacters = parent.characters
            let storage = textView.textStorage
            let entireText = NSRange(location: 0, length: storage.length)
            var previousLinks: [NSRange] = []
            storage.enumerateAttribute(.link, in: entireText) { value, range, _ in
                if value != nil { previousLinks.append(range) }
            }
            let links = ReviewMentionText.links(in: textView.text, characters: parent.characters)
            guard !previousLinks.isEmpty || !links.isEmpty else { return }

            storage.beginEditing()
            for range in previousLinks { storage.removeAttribute(.link, range: range) }
            for (range, character) in links {
                guard let url = URL(string: "redfruit-character://mention/\(character.id)") else { continue }
                storage.addAttribute(.link, value: url, range: range)
            }
            storage.endEditing()
            if textView.typingAttributes[.link] != nil {
                textView.typingAttributes.removeValue(forKey: .link)
            }
        }

        func installMentionTap(on textView: UITextView) {
            let tap = UITapGestureRecognizer(target: self, action: #selector(openMention))
            tap.delegate = self
            textView.addGestureRecognizer(tap)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            tappedMentionID = nil
            guard let textView, !textView.isFirstResponder else { return false }
            let point = touch.location(in: textView)
            guard let position = textView.closestPosition(to: point) else { return false }
            let index = textView.offset(from: textView.beginningOfDocument, to: position)
            let storage = textView.textStorage
            for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
                var range = NSRange()
                guard let url = storage.attribute(.link, at: candidate, effectiveRange: &range) as? URL,
                      let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                      let end = textView.position(from: start, offset: range.length),
                      let linkRange = textView.textRange(from: start, to: end),
                      textView.selectionRects(for: linkRange).contains(where: { $0.rect.contains(point) }) else { continue }
                tappedMentionID = url.lastPathComponent
                return true
            }
            return false
        }

        @objc private func openMention() {
            guard let id = tappedMentionID,
                  let character = parent.characters.first(where: { $0.id == id }) else { return }
            parent.onOpenMention(character)
        }

        private func scrollCaretIntoView(_ textView: UITextView, animated: Bool) {
            guard let selection = textView.selectedTextRange,
                  let scrollView = parentScrollView(for: textView) else { return }

            let caretRect = textView.convert(textView.caretRect(for: selection.start), to: scrollView)
            var visibleRect = scrollView.bounds.inset(by: scrollView.adjustedContentInset)
            if let keyboardFrame = keyboardFrameInScreen, let window = scrollView.window {
                let keyboardFrameInWindow = window.convert(keyboardFrame, from: nil)
                let keyboardTop = scrollView.convert(CGPoint(x: 0, y: keyboardFrameInWindow.minY), from: window).y
                visibleRect.size.height = max(0, min(visibleRect.maxY, keyboardTop) - visibleRect.minY)
            }

            let margin: CGFloat = 32
            var offset = scrollView.contentOffset
            if caretRect.minY < visibleRect.minY + margin {
                offset.y -= visibleRect.minY + margin - caretRect.minY
            } else if caretRect.maxY > visibleRect.maxY - margin {
                offset.y += caretRect.maxY - visibleRect.maxY + margin
            } else { return }

            let minimumOffset = -scrollView.adjustedContentInset.top
            let maximumOffset = max(minimumOffset, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
            offset.y = min(max(offset.y, minimumOffset), maximumOffset)
            scrollView.setContentOffset(offset, animated: animated)
        }

        private func parentScrollView(for textView: UITextView) -> UIScrollView? {
            var view = textView.superview
            while let currentView = view {
                if let scrollView = currentView as? UIScrollView { return scrollView }
                view = currentView.superview
            }
            return nil
        }
    }
}
private struct RatingScorePicker: View {
    let title: String
    let initialRating: Double?
    let onCommit: (Double?) -> Void
    let accessibilityIdentifier: String
    var usesDarkAppearance = false
    let isCompact: Bool
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    init(
        title: String = "评分",
        initialRating: Double?,
        usesDarkAppearance: Bool = false,
        accessibilityIdentifier: String = "personal-rating-score",
        isCompact: Bool = false,
        onCommit: @escaping (Double?) -> Void
    ) {
        self.title = title
        self.initialRating = initialRating
        self.usesDarkAppearance = usesDarkAppearance
        self.accessibilityIdentifier = accessibilityIdentifier
        self.isCompact = isCompact
        self.onCommit = onCommit
        self._draft = State(initialValue: initialRating.map { String(format: "%.1f", $0) } ?? "")
    }

    var body: some View {
        Group {
            if isCompact {
                ratingFields
            } else {
                ratingFields
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(accessibilityIdentifier)
            }
        }
        .onChange(of: initialRating) { _, value in
            guard !isFocused else { return }
            draft = value.map { String(format: "%.1f", $0) } ?? ""
        }
        .onChange(of: isFocused) { wasFocused, focused in
            PerformanceDiagnostics.shared.action(focused ? "开始输入评分" : "结束输入评分", sampleNextFrame: true)
            if wasFocused && !focused { commitDraft() }
        }
    }

    private var ratingFields: some View {
        HStack(spacing: isCompact ? 2 : 10) {
            if isCompact {
                if isFocused && !draft.isEmpty { clearRatingButton }
            } else {
                Label(title, systemImage: "number")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
            }
            TextField(
                "",
                text: $draft,
                prompt: Text(isCompact ? "—" : "未评分")
                    .foregroundColor(
                        usesDarkAppearance ? Color.white.opacity(0.62) : Color.secondary
                    )
            )
                .font(isCompact ? .subheadline.weight(.semibold) : .system(.body, design: .rounded).weight(.semibold))
                .textFieldStyle(.plain)
                .foregroundStyle(usesDarkAppearance ? Color.white : Color.primary)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($isFocused)
                .submitLabel(.done)
                .accessibilityLabel(isCompact ? "角色评分" : title)
                .accessibilityIdentifier(inputAccessibilityIdentifier)
                .frame(minWidth: isCompact ? 44 : 56, minHeight: AppLayout.minimumControlHeight)
                .frame(width: isCompact ? 44 : nil)
                .onSubmit(commitDraft)

            if !isCompact && !draft.isEmpty { clearRatingButton }
        }
        .frame(maxWidth: isCompact ? nil : .infinity, minHeight: AppLayout.minimumControlHeight, alignment: .leading)
        .padding(.horizontal, isCompact ? 0 : 12)
        .background(
            isCompact
                ? Color.clear
                : (usesDarkAppearance ? Color.white.opacity(0.08) : Color(uiColor: .tertiarySystemGroupedBackground))
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .foregroundStyle(usesDarkAppearance ? Color.white : Color.primary)
        .tint(usesDarkAppearance ? DetailTheme.accent : Color.accentColor)
    }

    private var clearRatingButton: some View {
        Button {
            draft = ""
            onCommit(nil)
            isFocused = false
        } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(usesDarkAppearance ? Color.white.opacity(0.82) : Color.secondary)
                .frame(width: isCompact ? 24 : AppLayout.minimumControlHeight, height: AppLayout.minimumControlHeight)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除评分")
        .accessibilityIdentifier("\(accessibilityIdentifier)-clear")
    }

    private var inputAccessibilityIdentifier: String {
        accessibilityIdentifier == "personal-rating-score"
            ? "personal-rating-input"
            : "\(accessibilityIdentifier)-input"
    }

    private func commitDraft() {
        let valueText = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !valueText.isEmpty else {
            onCommit(nil)
            draft = ""
            return
        }
        guard let value = Double(valueText) else {
            draft = initialRating.map { String(format: "%.1f", $0) } ?? ""
            return
        }
        let normalized = RatingScale.normalized(value)
        onCommit(normalized)
        draft = String(format: "%.1f", normalized)
    }
}
