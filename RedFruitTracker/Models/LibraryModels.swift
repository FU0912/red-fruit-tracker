import Foundation
import SwiftData

enum RatingScale {
    static let maximum = 10.0

    static func normalized(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let rounded = (value * 10).rounded() / 10
        return min(max(rounded, 0), maximum)
    }

    static func fromLegacyFiveStar(_ value: Double) -> Double {
        guard value >= 0, value <= 5 else { return normalized(value) }
        return normalized(value * 2)
    }
}

enum LibrarySearchScope: String, CaseIterable, Identifiable, Sendable {
    case title
    case intro
    case tags
    case review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return "作品名"
        case .intro: return "简介"
        case .tags: return "标签"
        case .review: return "我的评价"
        }
    }

    var placeholder: String {
        switch self {
        case .title: return "搜索作品名"
        case .intro: return "搜索简介"
        case .tags: return "搜索标签，或输入 #标签"
        case .review: return "搜索我的评价"
        }
    }
}

enum LibrarySearch {
    static func matches(title: String, tags: String, intro: String, query: String) -> Bool {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return true }
        if keyword.hasPrefix("#") {
            let requestedTags = keyword
                .split { $0 == "#" || $0 == " " || $0 == "　" || $0 == "," || $0 == "，" }
                .map(String.init)
                .filter { !$0.isEmpty }
            let availableTags = tagValues(tags)
            return !requestedTags.isEmpty && requestedTags.allSatisfy { requested in
                availableTags.contains { $0.localizedCaseInsensitiveCompare(requested) == .orderedSame }
            }
        }
        return title.localizedCaseInsensitiveContains(keyword)
            || intro.localizedCaseInsensitiveContains(keyword)
            || tags.localizedCaseInsensitiveContains(keyword)
    }

    static func matches(
        title: String,
        tags: String,
        intro: String,
        review: String,
        query: String,
        scope: LibrarySearchScope = .title
    ) -> Bool {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return true }

        if keyword.hasPrefix("#") {
            let requestedTags = keyword
                .split { $0 == "#" || $0 == " " || $0 == "　" || $0 == "," || $0 == "，" }
                .map(String.init)
                .filter { !$0.isEmpty }
            let availableTags = tagValues(tags)
            return !requestedTags.isEmpty && requestedTags.allSatisfy { requested in
                availableTags.contains { $0.localizedCaseInsensitiveCompare(requested) == .orderedSame }
            }
        }

        switch scope {
        case .title:
            return title.localizedCaseInsensitiveContains(keyword)
        case .intro:
            return intro.localizedCaseInsensitiveContains(keyword)
        case .tags:
            return tags.localizedCaseInsensitiveContains(keyword)
        case .review:
            return review.localizedCaseInsensitiveContains(keyword)
        }
    }
}

func tagValues(_ value: String) -> [String] {
    value
        .components(separatedBy: CharacterSet(charactersIn: ",，、|丨·/"))
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}

enum SeriesCompletionStatus: String, CaseIterable, Identifiable {
    case completed
    case ongoing
    case unknown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .completed: return "已完结"
        case .ongoing: return "未完结"
        case .unknown: return "未选择"
        }
    }
}

enum RelatedIPGroup {
    static func key(existingKey: String?, sourceSeriesID: String) -> String {
        let trimmedKey = existingKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedKey.isEmpty ? "related-ip:\(sourceSeriesID)" : trimmedKey
    }
}

enum ShelfState: String, CaseIterable, Identifiable {
    case unstarted
    case watching
    case finished
    case paused
    case dropped

    var id: String { rawValue }

    var title: String {
        switch self {
        case .unstarted: return "未开始"
        case .watching: return "观看中"
        case .finished: return "已看完"
        case .paused: return "暂时搁置"
        case .dropped: return "弃剧"
        }
    }

    var systemImage: String {
        switch self {
        case .unstarted: return "bookmark"
        case .watching: return "play.circle.fill"
        case .finished: return "checkmark.circle.fill"
        case .paused: return "pause.circle.fill"
        case .dropped: return "minus.circle.fill"
        }
    }

    static func resolve(_ rawValue: String?) -> Self {
        guard let rawValue, let state = Self(rawValue: rawValue) else {
            return .unstarted
        }
        return state
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all
    case appointments
    case followed
    case serializing
    case completed
    case ongoing
    case unknown
    case unstarted
    case watching
    case finished
    case ratingRanking
    case paused
    case dropped

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部作品"
        case .completed: return "已完结"
        case .ongoing: return "未完结"
        case .unknown: return "未选择"
        case .appointments: return "预约"
        case .followed: return "追更"
        case .serializing: return "连载"
        case .unstarted: return "未开始"
        case .watching: return "观看中"
        case .finished: return "已看完"
        case .ratingRanking: return "我的评分排行"
        case .paused: return "暂时搁置"
        case .dropped: return "弃剧"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "books.vertical"
        case .completed: return "checkmark.seal"
        case .ongoing: return "clock"
        case .unknown: return "questionmark.circle"
        case .appointments: return "calendar.badge.clock"
        case .followed: return "bell.badge"
        case .serializing: return "dot.radiowaves.left.and.right"
        case .unstarted: return "bookmark"
        case .watching: return "play.circle"
        case .finished: return "checkmark.circle"
        case .ratingRanking: return "star"
        case .paused: return "pause.circle"
        case .dropped: return "minus.circle"
        }
    }
}

enum TagStatisticsPeriod: Hashable, Identifiable, Sendable {
    case all
    case month
    case year(Int)

    var id: String {
        switch self {
        case .all: return "all"
        case .month: return "month"
        case .year(let year): return "year-\(year)"
        }
    }

    var title: String {
        switch self {
        case .all: return "全部"
        case .month: return "本月"
        case .year(_): return "按年"
        }
    }

    func includes(_ date: Date?, now: Date, calendar: Calendar) -> Bool {
        guard self != .all else { return true }
        guard let date else { return false }

        switch self {
        case .all:
            return true
        case .month:
            return calendar.dateInterval(of: .month, for: now)?.contains(date) == true
        case .year(let selectedYear):
            return calendar.component(.year, from: date) == selectedYear
        }
    }
}

struct TagStatisticsSeriesInput: Equatable, Sendable {
    let sourceSeriesID: String
    let tagsText: String
    let createdAt: Date
}

struct TagStatisticsEpisodeInput: Equatable, Sendable {
    let sourceSeriesID: String
    let isWatched: Bool
    let watchedAt: Date?
}

struct TagStatisticsPersonalInput: Equatable, Sendable {
    let sourceSeriesID: String
    let followedAt: Date?
    let viewingStatusChangedAt: Date?
}

struct TagStatisticsInput: Equatable, Sendable {
    let series: [TagStatisticsSeriesInput]
    let episodes: [TagStatisticsEpisodeInput]
    let personalRecords: [TagStatisticsPersonalInput]
}

struct TagStatisticsRequest: Equatable, Sendable {
    let input: TagStatisticsInput
    let period: TagStatisticsPeriod
}

struct TagStatisticsSlice: Identifiable, Equatable, Sendable {
    let tag: String
    let proportion: Double

    var id: String { tag }
}

struct TagStatisticsSummary: Equatable, Sendable {
    let workCount: Int
    let slices: [TagStatisticsSlice]
}

enum TagStatistics {
    static func input(
        series: [SeriesRecord],
        episodes: [EpisodeRecord],
        personalRecords: [PersonalRecord] = []
    ) -> TagStatisticsInput {
        TagStatisticsInput(
            series: series.map {
                TagStatisticsSeriesInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    tagsText: $0.tagsText,
                    createdAt: $0.createdAt
                )
            },
            episodes: episodes.map {
                TagStatisticsEpisodeInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    isWatched: $0.isWatched,
                    watchedAt: $0.watchedAt
                )
            },
            personalRecords: personalRecords.map {
                TagStatisticsPersonalInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    followedAt: $0.followedAt,
                    viewingStatusChangedAt: $0.viewingStatusChangedAt
                )
            }
        )
    }

    static func summary(
        series: [SeriesRecord],
        episodes: [EpisodeRecord],
        personalRecords: [PersonalRecord] = [],
        period: TagStatisticsPeriod,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> TagStatisticsSummary {
        summary(
            input: input(series: series, episodes: episodes, personalRecords: personalRecords),
            period: period,
            now: now,
            calendar: calendar
        )
    }

    static func summary(
        input: TagStatisticsInput,
        period: TagStatisticsPeriod,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> TagStatisticsSummary {
        let watchedDatesBySeries = Dictionary(
            grouping: input.episodes.filter(\.isWatched),
            by: \.sourceSeriesID
        ).mapValues { $0.compactMap(\.watchedAt) }
        let personalBySeries = Dictionary(grouping: input.personalRecords, by: \.sourceSeriesID)
            .compactMapValues { records in
                records.compactMap(\.viewingStatusChangedAt).max()
                    ?? records.compactMap(\.followedAt).max()
            }
        let includedSeries = input.series.filter { record in
            guard period != .all else { return true }
            if let watchedDates = watchedDatesBySeries[record.sourceSeriesID], !watchedDates.isEmpty {
                if watchedDates.contains(where: { period.includes($0, now: now, calendar: calendar) }) {
                    return true
                }
                if period.includes(personalBySeries[record.sourceSeriesID], now: now, calendar: calendar) {
                    return true
                }
                return period.includes(record.createdAt, now: now, calendar: calendar)
            }
            let fallbackDate = personalBySeries[record.sourceSeriesID] ?? record.createdAt
            return period.includes(fallbackDate, now: now, calendar: calendar)
        }

        guard !includedSeries.isEmpty else {
            return TagStatisticsSummary(workCount: 0, slices: [])
        }

        var contributions: [String: Double] = [:]
        for record in includedSeries {
            let tags = Array(Set(tagValues(record.tagsText))).sorted()
            let categories = tags.isEmpty ? ["未分类"] : tags
            let contribution = 1 / Double(categories.count)
            for tag in categories {
                contributions[tag, default: 0] += contribution
            }
        }

        let totalContribution = contributions.values.reduce(0, +)
        let slices = contributions
            .map { TagStatisticsSlice(tag: $0.key, proportion: $0.value / totalContribution) }
            .sorted {
                if $0.proportion == $1.proportion { return $0.tag.localizedStandardCompare($1.tag) == .orderedAscending }
                return $0.proportion > $1.proportion
            }
        return TagStatisticsSummary(workCount: includedSeries.count, slices: slices)
    }

    static func yearOptions(
        in input: TagStatisticsInput,
        currentYear: Int,
        calendar: Calendar = .current
    ) -> [Int] {
        let dates = input.series.map(\.createdAt)
            + input.personalRecords.compactMap(\.followedAt)
            + input.personalRecords.compactMap(\.viewingStatusChangedAt)
            + input.episodes.compactMap(\.watchedAt)
        return Set(dates.map { calendar.component(.year, from: $0) })
            .union([currentYear])
            .sorted(by: >)
    }
}

enum HeatTrendGranularity {
    case day
    case week
    case month

    func bucketStart(for date: Date, calendar: Calendar) -> Date {
        switch self {
        case .day: return calendar.startOfDay(for: date)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        case .month: return calendar.dateInterval(of: .month, for: date)?.start ?? date
        }
    }
}

struct BatchRefreshProgress: Codable, Equatable {
    let total: Int
    private(set) var succeeded = 0
    private(set) var failed = 0
    var completed: Int { succeeded + failed }

    mutating func record(success: Bool) {
        guard completed < total else { return }
        if success { succeeded += 1 } else { failed += 1 }
    }
}

struct HeatTrendSample: Identifiable, Equatable {
    let date: Date
    let value: Double
    let highestObserved: Double
    let lowestObserved: Double
    let observationCount: Int

    var id: Date { date }
}

enum HeatTrendAggregation {
    static func samples(
        from snapshots: [OfficialSnapshot],
        granularity: HeatTrendGranularity,
        value: (OfficialSnapshot) -> Double?,
        calendar: Calendar = .current
    ) -> [HeatTrendSample] {
        let values = snapshots.compactMap { snapshot -> (Date, Double)? in
            guard let number = value(snapshot), number.isFinite, number >= 0 else { return nil }
            return (snapshot.capturedAt, number)
        }
        let groups = Dictionary(grouping: values) { item in
            granularity.bucketStart(for: item.0, calendar: calendar)
        }

        return groups.keys.sorted().compactMap { bucket in
            guard let points = groups[bucket]?.sorted(by: { $0.0 < $1.0 }),
                  let first = points.first,
                  let last = points.last else {
                return nil
            }
            let numbers = points.map(\.1)
            return HeatTrendSample(
                date: bucket,
                value: last.1,
                highestObserved: numbers.max() ?? last.1,
                lowestObserved: numbers.min() ?? last.1,
                observationCount: points.count
            )
        }
    }
}

enum RatingPresentation {
    static func officialText(_ rating: Double?) -> String {
        guard let rating else { return "官方暂无评分" }
        return "官方 \(formatted(rating))"
    }

    static func personalText(_ rating: Double?) -> String? {
        guard let rating else { return nil }
        return "我的 \(formatted(rating))"
    }

    private static func formatted(_ rating: Double) -> String {
        String(format: "%.1f", rating)
    }
}

struct SeasonCountComparison: Codable, Equatable {
    let before: [Int: Int]
    let after: [Int: Int]

    var seasonNumbers: [Int] {
        Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
    }

    static func episodeTotal(_ counts: [Int: Int]) -> Int? {
        guard counts.values.allSatisfy({ $0 > 0 }) else { return nil }
        return counts.values.reduce(0, +)
    }
}

struct SeasonCountChange: Identifiable, Equatable {
    let sourceSeriesID: String
    let capturedAt: Date
    let previousSeasonCount: Int?
    let currentSeasonCount: Int?
    let previousEpisodeCount: Int?
    let currentEpisodeCount: Int?
    let comparison: SeasonCountComparison?

    var id: String {
        "\(sourceSeriesID)-\(capturedAt.timeIntervalSinceReferenceDate)"
    }
}

enum SeasonChangeHistory {
    static func changes(from snapshots: [OfficialSnapshot]) -> [SeasonCountChange] {
        Dictionary(grouping: snapshots, by: \.sourceSeriesID)
            .flatMap { sourceSeriesID, values -> [SeasonCountChange] in
                let ordered = values.sorted { $0.capturedAt < $1.capturedAt }
                var previous: OfficialSnapshot?
                var changes: [SeasonCountChange] = []
                for current in ordered {
                    let comparison = current.seasonCountComparisonData.flatMap {
                        try? JSONDecoder().decode(SeasonCountComparison.self, from: $0)
                    }
                    let seasonChanged = previous?.seasonCount != nil
                        && current.seasonCount != nil
                        && previous?.seasonCount != current.seasonCount
                    let episodeChanged = previous?.episodeCount != nil
                        && current.episodeCount != nil
                        && previous?.episodeCount != current.episodeCount
                    let hasChanges = comparison.map { !$0.seasonNumbers.isEmpty } ?? (seasonChanged || episodeChanged)
                    if current.isSeasonChangeHidden != true, hasChanges {
                        changes.append(SeasonCountChange(
                            sourceSeriesID: sourceSeriesID,
                            capturedAt: current.capturedAt,
                            previousSeasonCount: comparison.map { $0.before.count } ?? previous?.seasonCount,
                            currentSeasonCount: comparison.map { $0.after.count } ?? current.seasonCount,
                            previousEpisodeCount: comparison == nil
                                ? previous?.episodeCount
                                : comparison.flatMap { SeasonCountComparison.episodeTotal($0.before) },
                            currentEpisodeCount: comparison == nil
                                ? current.episodeCount
                                : comparison.flatMap { SeasonCountComparison.episodeTotal($0.after) },
                            comparison: comparison
                        ))
                    }
                    if current.seasonCount != nil || current.episodeCount != nil { previous = current }
                }
                return changes
            }
            .sorted { $0.capturedAt > $1.capturedAt }
    }
}

enum EpisodeProgressSupport {
    static func selectedEpisode(_ value: Int, totalEpisodeCount: Int) -> Int? {
        guard value > 0, totalEpisodeCount > 0 else { return nil }
        return min(value, totalEpisodeCount)
    }

    static func summary(watchedCount: Int, totalEpisodeCount: Int) -> String {
        guard totalEpisodeCount > 0 else { return "集数待补" }
        return "已看 \(max(0, watchedCount)) / 共\(totalEpisodeCount)集"
    }
}

enum SeasonEpisodeCount {
    static func latest(existing: Int, reported: Int, observed: Int = 0) -> Int {
        if reported > 0 { return max(reported, observed) }
        return existing > 0 ? existing : observed
    }
}

enum SeriesLinkPolicy {
    static func primary(existing: String?, incoming: String?) -> String? {
        let current = existing?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let proposed = incoming?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if isDetailPage(current), let proposed, !isDetailPage(proposed) {
            return proposed
        }
        return current ?? proposed
    }

    private static func isDetailPage(_ value: String?) -> Bool {
        guard let value,
              let components = URLComponents(string: value),
              let host = components.host?.lowercased(),
              ["hongguoduanju.com", "www.hongguoduanju.com"].contains(host),
              components.path == "/detail" else {
            return false
        }
        return components.queryItems?.contains { $0.name.lowercased() == "series_id" } == true
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

@Model
final class SeriesRecord {
    @Attribute(.unique) var sourceSeriesID: String
    var title: String
    var sourceURL: String?
    var coverURL: String?
    @Attribute(.externalStorage) var relatedScreenshotData: Data?
    var onlineDate: Date?
    var intro: String
    var tagsText: String
    var officialRating: Double?
    var officialRatingCount: Int?
    var officialHeatScore: Double?
    var officialHeatText: String?
    var completionStatus: String?
    var isSerializing: Bool = false
    var manualSeasonCount: Int?
    /// Shared key used to group adaptations of the same IP. It is deliberately
    /// separate from the title because different adaptations often have small
    /// title changes while still belonging to one source IP.
    var relatedIPKey: String?
    var originalTitle: String?
    var originalCoverURL: String?
    var originalURL: String?
    var originalRating: Double?
    var originalStatus: String?
    var createdAt: Date
    var updatedAt: Date

    init(
        sourceSeriesID: String,
        title: String,
        sourceURL: String? = nil,
        coverURL: String? = nil,
        relatedScreenshotData: Data? = nil,
        onlineDate: Date? = nil,
        intro: String = "",
        tagsText: String = "",
        officialRating: Double? = nil,
        officialRatingCount: Int? = nil,
        officialHeatScore: Double? = nil,
        officialHeatText: String? = nil,
        completionStatus: String? = nil,
        isSerializing: Bool = false,
        manualSeasonCount: Int? = nil,
        relatedIPKey: String? = nil,
        originalTitle: String? = nil,
        originalCoverURL: String? = nil,
        originalURL: String? = nil,
        originalRating: Double? = nil,
        originalStatus: String? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.sourceSeriesID = sourceSeriesID
        self.title = title
        self.sourceURL = sourceURL
        self.coverURL = coverURL
        self.relatedScreenshotData = relatedScreenshotData
        self.onlineDate = onlineDate
        self.intro = intro
        self.tagsText = tagsText
        self.officialRating = officialRating
        self.officialRatingCount = officialRatingCount
        self.officialHeatScore = officialHeatScore
        self.officialHeatText = officialHeatText
        self.completionStatus = completionStatus
        self.isSerializing = isSerializing
        self.manualSeasonCount = manualSeasonCount
        self.relatedIPKey = relatedIPKey
        self.originalTitle = originalTitle
        self.originalCoverURL = originalCoverURL
        self.originalURL = originalURL
        self.originalRating = originalRating
        self.originalStatus = originalStatus
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

@Model
final class SeasonRecord {
    @Attribute(.unique) var sourceSeasonKey: String
    var sourceSeriesID: String
    var seasonNumber: Int
    var title: String
    var episodeCount: Int
    var isUnverifiedSeason: Bool?
    var isManualSeason: Bool?
    var sourceURL: String?
    var myRating: Double?
    var review: String = ""
    var updatedAt: Date

    init(
        sourceSeriesID: String,
        seasonNumber: Int,
        title: String = "",
        episodeCount: Int = 0,
        sourceURL: String? = nil,
        myRating: Double? = nil,
        review: String = ""
    ) {
        self.sourceSeasonKey = "\(sourceSeriesID)#\(seasonNumber)"
        self.sourceSeriesID = sourceSeriesID
        self.seasonNumber = seasonNumber
        self.title = title
        self.episodeCount = episodeCount
        self.sourceURL = sourceURL
        self.myRating = myRating
        self.review = review
        self.updatedAt = .now
    }
}

@Model
final class EpisodeRecord {
    @Attribute(.unique) var sourceVid: String
    var sourceSeriesID: String
    var seasonNumber: Int
    var episodeNumber: Int
    var title: String
    var webURL: String?
    var isWatched: Bool
    var watchedAt: Date?

    init(
        sourceVid: String,
        sourceSeriesID: String,
        seasonNumber: Int,
        episodeNumber: Int,
        title: String = "",
        webURL: String? = nil,
        isWatched: Bool = false,
        watchedAt: Date? = nil
    ) {
        self.sourceVid = sourceVid
        self.sourceSeriesID = sourceSeriesID
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.webURL = webURL
        self.isWatched = isWatched
        self.watchedAt = watchedAt
    }
}

@Model
final class PersonalRecord {
    @Attribute(.unique) var sourceSeriesID: String
    var currentSeasonNumber: Int?
    var currentEpisodeNumber: Int?
    var myRating: Double?
    var characterRatingsJSON: String?
    var review: String
    var localShelfState: String
    /// User intent is separate from the viewing state. A work can be paused or
    /// finished while still being followed for a future season or update.
    var followsUpdates: Bool = false
    var followedAt: Date?
    var viewingStatusChangedAt: Date?
    var nextSeasonDate: Date?
    // Optional so stores created before the appointment flag was introduced
    // can add the field without a destructive migration.
    var nextSeasonDateUnknown: Bool?
    var updatedAt: Date

    init(sourceSeriesID: String) {
        self.sourceSeriesID = sourceSeriesID
        self.review = ""
        self.localShelfState = "unstarted"
        self.followsUpdates = false
        self.followedAt = nil
        self.viewingStatusChangedAt = nil
        self.nextSeasonDate = nil
        self.nextSeasonDateUnknown = false
        self.updatedAt = .now
    }
}

enum CharacterRatingRole: String, CaseIterable, Identifiable, Codable, Sendable {
    case maleLead
    case femaleLead
    case femaleSupporting

    var id: String { rawValue }

    var title: String {
        switch self {
        case .maleLead: return "男主"
        case .femaleLead: return "女主"
        case .femaleSupporting: return "女配"
        }
    }
}

enum CharacterRatingDimension: String, CaseIterable, Identifiable, Codable, Sendable {
    case appearance
    case styling
    case personality
    case performance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return "颜值"
        case .styling: return "衣品／造型"
        case .personality: return "性格／人设"
        case .performance: return "角色表现"
        }
    }
}

struct CharacterRoleRatings: Codable, Equatable, Sendable {
    var appearance: Double?
    var styling: Double?
    var personality: Double?
    var performance: Double?

    subscript(_ dimension: CharacterRatingDimension) -> Double? {
        get {
            switch dimension {
            case .appearance: return appearance
            case .styling: return styling
            case .personality: return personality
            case .performance: return performance
            }
        }
        set {
            switch dimension {
            case .appearance: appearance = newValue
            case .styling: styling = newValue
            case .personality: personality = newValue
            case .performance: performance = newValue
            }
        }
    }

    var hasRatings: Bool {
        appearance != nil || styling != nil || personality != nil || performance != nil
    }

    var averageRating: Double? {
        let values = [
            appearance,
            styling,
            personality,
            performance
        ].compactMap { $0 }
        guard !values.isEmpty else { return nil }
        return RatingScale.normalized(values.reduce(0, +) / Double(values.count))
    }
}

enum CharacterIdentityPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case maleLead
    case femaleLead
    case maleSupporting
    case femaleSupporting
    case harem
    case npc
    case other
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .maleLead: return "男主"
        case .femaleLead: return "女主"
        case .maleSupporting: return "男配"
        case .femaleSupporting: return "女配"
        case .harem: return "后宫"
        case .npc: return "NPC"
        case .other: return "其他"
        case .custom: return "自定义"
        }
    }
}

struct CharacterReview: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var identity: String
    var rating: Double?
    var review: String
    var legacyRatings: CharacterRoleRatings?

    init(
        id: String = UUID().uuidString,
        name: String,
        identity: String,
        rating: Double? = nil,
        review: String = "",
        legacyRatings: CharacterRoleRatings? = nil
    ) {
        self.id = id
        self.name = name
        self.identity = identity
        self.rating = rating
        self.review = review
        self.legacyRatings = legacyRatings
    }
}

struct CharacterRatings: Codable, Equatable, Sendable {
    var maleLead = CharacterRoleRatings()
    var femaleLead = CharacterRoleRatings()
    var femaleSupporting = CharacterRoleRatings()
    var characters: [CharacterReview] = []
    var didMigrateLegacyRoles = false

    private enum CodingKeys: String, CodingKey {
        case maleLead
        case femaleLead
        case femaleSupporting
        case characters
        case didMigrateLegacyRoles
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        maleLead = try container.decodeIfPresent(CharacterRoleRatings.self, forKey: .maleLead) ?? CharacterRoleRatings()
        femaleLead = try container.decodeIfPresent(CharacterRoleRatings.self, forKey: .femaleLead) ?? CharacterRoleRatings()
        femaleSupporting = try container.decodeIfPresent(CharacterRoleRatings.self, forKey: .femaleSupporting) ?? CharacterRoleRatings()
        characters = try container.decodeIfPresent([CharacterReview].self, forKey: .characters) ?? []
        didMigrateLegacyRoles = try container.decodeIfPresent(Bool.self, forKey: .didMigrateLegacyRoles) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(maleLead, forKey: .maleLead)
        try container.encode(femaleLead, forKey: .femaleLead)
        try container.encode(femaleSupporting, forKey: .femaleSupporting)
        try container.encode(characters, forKey: .characters)
        try container.encode(didMigrateLegacyRoles, forKey: .didMigrateLegacyRoles)
    }

    var visibleCharacters: [CharacterReview] {
        guard !didMigrateLegacyRoles else { return characters }
        return characters + legacyCharacters
    }

    var ratedCharacters: [CharacterReview] {
        visibleCharacters.filter { $0.rating != nil }
    }

    mutating func migrateLegacyRolesIfNeeded() {
        guard !didMigrateLegacyRoles else { return }
        let existingIDs = Set(characters.map(\.id))
        characters.append(contentsOf: legacyCharacters.filter { !existingIDs.contains($0.id) })
        didMigrateLegacyRoles = true
    }

    private var legacyCharacters: [CharacterReview] {
        CharacterRatingRole.allCases.compactMap { role in
            let oldRatings = self[role]
            guard oldRatings.hasRatings else { return nil }
            return CharacterReview(
                id: "legacy-\(role.rawValue)",
                name: role.title,
                identity: role.title,
                rating: oldRatings.averageRating,
                legacyRatings: oldRatings
            )
        }
    }

    subscript(_ role: CharacterRatingRole) -> CharacterRoleRatings {
        get {
            switch role {
            case .maleLead: return maleLead
            case .femaleLead: return femaleLead
            case .femaleSupporting: return femaleSupporting
            }
        }
        set {
            switch role {
            case .maleLead: maleLead = newValue
            case .femaleLead: femaleLead = newValue
            case .femaleSupporting: femaleSupporting = newValue
            }
        }
    }

    static func decode(_ value: String?) -> Self {
        guard let value, let data = value.data(using: .utf8),
              let ratings = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self()
        }
        return ratings
    }

    var encodedJSON: String? {
        guard maleLead.hasRatings
            || femaleLead.hasRatings
            || femaleSupporting.hasRatings
            || !characters.isEmpty
            || didMigrateLegacyRoles,
              let data = try? JSONEncoder().encode(self) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

@Model
final class OfficialSnapshot {
    var sourceSeriesID: String
    var capturedAt: Date
    var officialRating: Double?
    var officialRatingCount: Int?
    var officialHeatScore: Double?
    var officialHeatText: String?
    var likeCount: Int?
    var favoriteCount: Int?
    var reviewCount: Int?
    var seasonCount: Int?
    var episodeCount: Int?
    var seasonCountComparisonData: Data?
    var isSeasonChangeHidden: Bool?

    init(sourceSeriesID: String, capturedAt: Date = .now) {
        self.sourceSeriesID = sourceSeriesID
        self.capturedAt = capturedAt
    }

    func clearLegacyRatingTrend() {
        officialRating = nil
        officialRatingCount = nil
    }
}

@Model
final class ImportInboxItem {
    @Attribute(.unique) var originalURL: String
    var importedAt: Date
    var status: String
    var failureMessage: String?

    init(originalURL: String, status: String = "pending") {
        self.originalURL = originalURL
        self.importedAt = .now
        self.status = status
    }
}

@Model
final class UpdateNotificationRecord {
    @Attribute(.unique) var id: String
    var sourceSeriesID: String
    var title: String
    var scheduledAt: Date
    // Optional for lightweight migration of existing notification records.
    var isDateUnknown: Bool?
    var isRead: Bool
    var createdAt: Date

    init(
        sourceSeriesID: String,
        title: String,
        scheduledAt: Date,
        isRead: Bool = false,
        createdAt: Date = .now,
        isDateUnknown: Bool = false
    ) {
        self.id = "\(sourceSeriesID)#\(scheduledAt.timeIntervalSinceReferenceDate)"
        self.sourceSeriesID = sourceSeriesID
        self.title = title
        self.scheduledAt = scheduledAt
        self.isDateUnknown = isDateUnknown
        self.isRead = isRead
        self.createdAt = createdAt
    }
}
