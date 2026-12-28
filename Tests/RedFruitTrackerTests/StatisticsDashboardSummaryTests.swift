import XCTest
@testable import RedFruitTracker

final class StatisticsDashboardSummaryTests: XCTestCase {
    func testDashboardSummaryKeepsExistingFilterCountsAndSeasonHistoryCount() throws {
        let completed = SeriesRecord(
            sourceSeriesID: "completed",
            title: "已完结",
            completionStatus: SeriesCompletionStatus.completed.rawValue,
            isSerializing: true
        )
        let ongoing = SeriesRecord(
            sourceSeriesID: "ongoing",
            title: "连载中",
            completionStatus: SeriesCompletionStatus.ongoing.rawValue,
            isSerializing: true
        )
        let unknown = SeriesRecord(sourceSeriesID: "unknown", title: "未选择")
        let paused = SeriesRecord(
            sourceSeriesID: "paused",
            title: "搁置",
            completionStatus: SeriesCompletionStatus.ongoing.rawValue
        )
        let dropped = SeriesRecord(
            sourceSeriesID: "dropped",
            title: "弃剧",
            completionStatus: SeriesCompletionStatus.completed.rawValue
        )

        let completedPersonal = PersonalRecord(sourceSeriesID: "completed")
        completedPersonal.localShelfState = ShelfState.finished.rawValue
        completedPersonal.myRating = 8.5
        completedPersonal.followsUpdates = true
        completedPersonal.nextSeasonDate = Date(timeIntervalSince1970: 1_800_000_000)
        var completedCharacters = CharacterRatings()
        completedCharacters.characters = [
            CharacterReview(name: "男主", identity: "男主", rating: 8.0),
            CharacterReview(name: "NPC", identity: "NPC", review: "未评分角色不进排行。")
        ]
        completedPersonal.characterRatingsJSON = completedCharacters.encodedJSON

        let ongoingPersonal = PersonalRecord(sourceSeriesID: "ongoing")
        ongoingPersonal.localShelfState = ShelfState.watching.rawValue
        var ongoingCharacters = CharacterRatings()
        ongoingCharacters.characters = [
            CharacterReview(name: "女主", identity: "女主", rating: 9.0)
        ]
        ongoingPersonal.characterRatingsJSON = ongoingCharacters.encodedJSON

        let pausedPersonal = PersonalRecord(sourceSeriesID: "paused")
        pausedPersonal.localShelfState = ShelfState.paused.rawValue

        let droppedPersonal = PersonalRecord(sourceSeriesID: "dropped")
        droppedPersonal.localShelfState = ShelfState.dropped.rawValue

        let firstDate = Date(timeIntervalSince1970: 100)
        let secondDate = Date(timeIntervalSince1970: 200)
        let firstSnapshot = OfficialSnapshot(sourceSeriesID: "completed", capturedAt: firstDate)
        firstSnapshot.seasonCount = 1
        firstSnapshot.episodeCount = 10

        let changedSnapshot = OfficialSnapshot(sourceSeriesID: "completed", capturedAt: secondDate)
        changedSnapshot.seasonCount = 2
        changedSnapshot.episodeCount = 20
        changedSnapshot.seasonCountComparisonData = try JSONEncoder().encode(
            SeasonCountComparison(before: [1: 10], after: [1: 10, 2: 10])
        )
        let hiddenSnapshot = OfficialSnapshot(sourceSeriesID: "hidden", capturedAt: secondDate)
        hiddenSnapshot.seasonCount = 2
        hiddenSnapshot.episodeCount = 20
        hiddenSnapshot.isSeasonChangeHidden = true
        hiddenSnapshot.seasonCountComparisonData = try JSONEncoder().encode(
            SeasonCountComparison(before: [1: 10], after: [1: 10, 2: 10])
        )

        let series = [completed, ongoing, unknown, paused, dropped]
        let personalRecords = [completedPersonal, ongoingPersonal, pausedPersonal, droppedPersonal]
        let snapshots = [changedSnapshot, firstSnapshot, hiddenSnapshot]
        let input = StatisticsDashboardInput.make(
            series: series,
            personalRecords: personalRecords,
            episodes: [],
            snapshots: snapshots
        )
        let summary = StatisticsDashboardCalculator.summary(from: input)

        XCTAssertEqual(summary.count(for: .all), 5)
        XCTAssertEqual(summary.count(for: .completed), 2)
        XCTAssertEqual(summary.count(for: .ongoing), 2)
        XCTAssertEqual(summary.count(for: .unknown), 1)
        XCTAssertEqual(summary.count(for: .appointments), 1)
        XCTAssertEqual(summary.count(for: .followed), 1)
        XCTAssertEqual(summary.count(for: .serializing), 1)
        XCTAssertEqual(summary.count(for: .ratingRanking), 1)
        XCTAssertEqual(summary.count(for: .unstarted), 1)
        XCTAssertEqual(summary.count(for: .watching), 1)
        XCTAssertEqual(summary.count(for: .finished), 1)
        XCTAssertEqual(summary.count(for: .paused), 1)
        XCTAssertEqual(summary.count(for: .dropped), 1)
        XCTAssertEqual(summary.ratedCharacterCount, 2)
        XCTAssertEqual(
            summary.seasonChangeCount,
            SeasonChangeHistory.changes(from: snapshots).count
        )
    }
}
