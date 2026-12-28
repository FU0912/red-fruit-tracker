import Foundation

struct StatisticsDashboardSeriesInput: Equatable, Sendable {
    let sourceSeriesID: String
    let tagsText: String
    let createdAt: Date
    let completionStatus: String?
    let isSerializing: Bool
}

struct StatisticsDashboardPersonalInput: Equatable, Sendable {
    let sourceSeriesID: String
    let localShelfState: String
    let myRating: Double?
    let followsUpdates: Bool
    let nextSeasonDate: Date?
    let followedAt: Date?
    let viewingStatusChangedAt: Date?
    let characterRatingsJSON: String?
}

struct StatisticsDashboardSnapshotInput: Equatable, Sendable {
    let sourceSeriesID: String
    let capturedAt: Date
    let seasonCount: Int?
    let episodeCount: Int?
    let seasonCountComparisonData: Data?
    let isSeasonChangeHidden: Bool
}

struct StatisticsDashboardInput: Equatable, Sendable {
    let series: [StatisticsDashboardSeriesInput]
    let personalRecords: [StatisticsDashboardPersonalInput]
    let episodes: [TagStatisticsEpisodeInput]
    let snapshots: [StatisticsDashboardSnapshotInput]

    static func make(
        series: [SeriesRecord],
        personalRecords: [PersonalRecord],
        episodes: [EpisodeRecord],
        snapshots: [OfficialSnapshot]
    ) -> Self {
        Self(
            series: series.map {
                StatisticsDashboardSeriesInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    tagsText: $0.tagsText,
                    createdAt: $0.createdAt,
                    completionStatus: $0.completionStatus,
                    isSerializing: $0.isSerializing
                )
            },
            personalRecords: personalRecords.map {
                StatisticsDashboardPersonalInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    localShelfState: $0.localShelfState,
                    myRating: $0.myRating,
                    followsUpdates: $0.followsUpdates,
                    nextSeasonDate: $0.nextSeasonDate,
                    followedAt: $0.followedAt,
                    viewingStatusChangedAt: $0.viewingStatusChangedAt,
                    characterRatingsJSON: $0.characterRatingsJSON
                )
            },
            episodes: episodes.map {
                TagStatisticsEpisodeInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    isWatched: $0.isWatched,
                    watchedAt: $0.watchedAt
                )
            },
            snapshots: snapshots.map {
                StatisticsDashboardSnapshotInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    capturedAt: $0.capturedAt,
                    seasonCount: $0.seasonCount,
                    episodeCount: $0.episodeCount,
                    seasonCountComparisonData: $0.seasonCountComparisonData,
                    isSeasonChangeHidden: $0.isSeasonChangeHidden == true
                )
            }
        )
    }

    var tagStatisticsInput: TagStatisticsInput {
        TagStatisticsInput(
            series: series.map {
                TagStatisticsSeriesInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    tagsText: $0.tagsText,
                    createdAt: $0.createdAt
                )
            },
            episodes: episodes,
            personalRecords: personalRecords.map {
                TagStatisticsPersonalInput(
                    sourceSeriesID: $0.sourceSeriesID,
                    followedAt: $0.followedAt,
                    viewingStatusChangedAt: $0.viewingStatusChangedAt
                )
            }
        )
    }
}

struct StatisticsDashboardSummary: Equatable, Sendable {
    static let empty = StatisticsDashboardSummary(
        counts: [:],
        seasonChangeCount: 0,
        ratedCharacterCount: 0
    )

    private let counts: [String: Int]
    let seasonChangeCount: Int
    let ratedCharacterCount: Int

    init(counts: [String: Int], seasonChangeCount: Int, ratedCharacterCount: Int) {
        self.counts = counts
        self.seasonChangeCount = seasonChangeCount
        self.ratedCharacterCount = ratedCharacterCount
    }

    func count(for filter: LibraryFilter) -> Int {
        counts[filter.rawValue, default: 0]
    }
}

enum StatisticsDashboardCalculator {
    static func summary(from input: StatisticsDashboardInput) -> StatisticsDashboardSummary {
        var personalBySeriesID: [String: StatisticsDashboardPersonalInput] = [:]
        for personal in input.personalRecords where personalBySeriesID[personal.sourceSeriesID] == nil {
            personalBySeriesID[personal.sourceSeriesID] = personal
        }
        let ratedSeriesIDs = Set(
            input.personalRecords
                .filter { $0.myRating != nil }
                .map(\.sourceSeriesID)
        )

        var counts: [String: Int] = [LibraryFilter.all.rawValue: input.series.count]
        for series in input.series {
            let personal = personalBySeriesID[series.sourceSeriesID]

            if series.completionStatus == SeriesCompletionStatus.completed.rawValue {
                counts[LibraryFilter.completed.rawValue, default: 0] += 1
            }
            if series.completionStatus == SeriesCompletionStatus.ongoing.rawValue {
                counts[LibraryFilter.ongoing.rawValue, default: 0] += 1
            }
            if series.completionStatus == nil
                || series.completionStatus == SeriesCompletionStatus.unknown.rawValue {
                counts[LibraryFilter.unknown.rawValue, default: 0] += 1
            }
            if personal?.nextSeasonDate != nil {
                counts[LibraryFilter.appointments.rawValue, default: 0] += 1
            }
            if personal?.followsUpdates == true {
                counts[LibraryFilter.followed.rawValue, default: 0] += 1
            }
            if series.isSerializing
                && series.completionStatus != SeriesCompletionStatus.completed.rawValue {
                counts[LibraryFilter.serializing.rawValue, default: 0] += 1
            }
            if ratedSeriesIDs.contains(series.sourceSeriesID) {
                counts[LibraryFilter.ratingRanking.rawValue, default: 0] += 1
            }

            let shelfState = ShelfState.resolve(personal?.localShelfState)
            counts[shelfState.rawValue, default: 0] += 1
        }

        return StatisticsDashboardSummary(
            counts: counts,
            seasonChangeCount: seasonChangeCount(from: input.snapshots),
            ratedCharacterCount: input.personalRecords.reduce(into: 0) { count, personal in
                count += CharacterRatings.decode(personal.characterRatingsJSON).ratedCharacters.count
            }
        )
    }

    private static func seasonChangeCount(from snapshots: [StatisticsDashboardSnapshotInput]) -> Int {
        let snapshotsBySeries = Dictionary(grouping: snapshots, by: \.sourceSeriesID)
        let decoder = JSONDecoder()

        return snapshotsBySeries.values.reduce(into: 0) { count, values in
            let ordered = values.sorted { $0.capturedAt < $1.capturedAt }
            var previousSeasonCount: Int?
            var previousEpisodeCount: Int?

            for current in ordered {
                let comparison = current.seasonCountComparisonData.flatMap {
                    try? decoder.decode(SeasonCountComparison.self, from: $0)
                }
                let seasonChanged = previousSeasonCount != nil
                    && current.seasonCount != nil
                    && previousSeasonCount != current.seasonCount
                let episodeChanged = previousEpisodeCount != nil
                    && current.episodeCount != nil
                    && previousEpisodeCount != current.episodeCount
                let hasChanges = comparison.map { !$0.seasonNumbers.isEmpty } ?? (seasonChanged || episodeChanged)

                if !current.isSeasonChangeHidden && hasChanges {
                    count += 1
                }
                if current.seasonCount != nil || current.episodeCount != nil {
                    previousSeasonCount = current.seasonCount
                    previousEpisodeCount = current.episodeCount
                }
            }
        }
    }
}
