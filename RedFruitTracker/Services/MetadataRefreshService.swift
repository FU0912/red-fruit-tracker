import Foundation
import SwiftData

enum MetadataRefreshOutcome {
    case updated(issues: [String])
    case alreadyRunning
    case removed
}

@MainActor
enum MetadataRefreshService {
    private static var activeSeriesIDs = Set<String>()

    static func refresh(
        _ series: SeriesRecord, in context: ModelContext, service: PublicMetadataService = .shared
    ) async throws -> MetadataRefreshOutcome {
        let sourceID = series.sourceSeriesID
        guard activeSeriesIDs.insert(sourceID).inserted else { return .alreadyRunning }
        defer { activeSeriesIDs.remove(sourceID) }

        guard let sourceURL = series.sourceURL,
              let url = URL(string: sourceURL),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw MetadataRefreshError(step: "检查作品链接", error: PublicMetadataError.unsupportedURL)
        }

        let knownLinks: [Int: String]
        do {
            let storedSeasons = try context.fetch(FetchDescriptor<SeasonRecord>(
                predicate: #Predicate<SeasonRecord> { $0.sourceSeriesID == sourceID }
            ))
            knownLinks = Dictionary(storedSeasons.compactMap { season in
                season.sourceURL.map { (season.seasonNumber, $0) }
            }, uniquingKeysWith: { first, _ in first })
        } catch {
            throw MetadataRefreshError(step: "读取本地季集", error: error)
        }
        let metadata = try await service.fetch(from: url, refresh: true, knownSeasonLinks: knownLinks)
        do {
            return try await apply(metadata, to: series, in: context)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as MetadataRefreshError {
            throw error
        } catch {
            throw MetadataRefreshError(step: "读取本地作品资料", error: error)
        }
    }

    private static func apply(_ metadata: PublicSeriesMetadata, to series: SeriesRecord, in context: ModelContext) async throws -> MetadataRefreshOutcome {
        let sourceID = series.sourceSeriesID
        try Task.checkCancellation()
        guard series.modelContext != nil, !series.isDeleted else { return .removed }

        let existingCover = series.coverURL
        let shouldReplaceCover = existingCover == nil || CoverURLSelector.shouldReplaceExisting(existingCover)
        let existingCoverIsLandscape = if let existingCover, !shouldReplaceCover {
            await CoverImageProbe.orientation(urlString: existingCover) == .landscape
        } else {
            false
        }
        try Task.checkCancellation()
        guard series.modelContext != nil, !series.isDeleted else { return .removed }

        let seasons: [SeasonRecord]
        let episodes: [EpisodeRecord]
        if metadata.seasons.isEmpty {
            seasons = []
            episodes = []
        } else {
            seasons = try context.fetch(FetchDescriptor<SeasonRecord>(
                predicate: #Predicate<SeasonRecord> { $0.sourceSeriesID == sourceID }
            ))
            episodes = try context.fetch(FetchDescriptor<EpisodeRecord>(
                predicate: #Predicate<EpisodeRecord> { $0.sourceSeriesID == sourceID }
            ))
        }
        let previousSeasonCounts = visibleSeasonCounts(seasons)
        let hasSnapshotData = metadata.officialHeatScore != nil
            || !(metadata.officialHeatText?.isEmpty ?? true)
            || !metadata.seasons.isEmpty
        let previousSnapshot = hasSnapshotData
            ? try context.fetch(FetchDescriptor<OfficialSnapshot>(
                predicate: #Predicate<OfficialSnapshot> { $0.sourceSeriesID == sourceID },
                sortBy: [SortDescriptor(\.capturedAt, order: .reverse)]
            )).first
            : nil

        if shouldReplaceCover {
            if let cover = metadata.coverURL?.trimmingCharacters(in: .whitespacesAndNewlines), !cover.isEmpty {
                series.coverURL = cover
            }
        } else if existingCoverIsLandscape {
            series.coverURL = metadata.coverURL?.trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfBlankForMetadata
        }

        if series.intro.isEmpty, let intro = metadata.intro, !intro.isEmpty { series.intro = intro }
        if series.tagsText.isEmpty, let tags = metadata.tagsText, !tags.isEmpty { series.tagsText = tags }
        if let rating = metadata.officialRating { series.officialRating = rating }
        if let count = metadata.officialRatingCount { series.officialRatingCount = count }
        if let heatScore = metadata.officialHeatScore { series.officialHeatScore = heatScore }
        if let heatText = metadata.officialHeatText, !heatText.isEmpty { series.officialHeatText = heatText }
        if let onlineDate = metadata.onlineDate { series.onlineDate = onlineDate }
        if series.relatedIPKey == nil, let sourceGroupID = metadata.sourceGroupID { series.relatedIPKey = sourceGroupID }
        let personal = try context.fetch(FetchDescriptor<PersonalRecord>(
            predicate: #Predicate<PersonalRecord> { $0.sourceSeriesID == sourceID }
        )).first
        let appointmentDate = personal?.nextSeasonDate
        let hasAppointment = appointmentDate != nil || personal?.nextSeasonDateUnknown == true
        let lastKnownSeason = seasons.filter {
            $0.isUnverifiedSeason != true && $0.isManualSeason != true && $0.episodeCount > 0
        }
            .map(\.seasonNumber).max() ?? 0
        let foundNewSeason = metadata.seasons.contains {
            $0.isOfficialSeason && $0.seasonNumber > max(1, lastKnownSeason)
                && ((!$0.isEpisodeCountEstimated && $0.episodeCount > 0) || !$0.episodes.isEmpty)
        }
        let fulfilledAppointment = hasAppointment && foundNewSeason
        let canApplyCompletion = !hasAppointment || fulfilledAppointment
        let isNowComplete = canApplyCompletion && metadata.completionStatus == SeriesCompletionStatus.completed.rawValue
        if canApplyCompletion, let completionStatus = metadata.completionStatus {
            series.completionStatus = completionStatus
        }
        if isNowComplete {
            series.isSerializing = false
            personal?.followsUpdates = false
            personal?.followedAt = nil
            personal?.updatedAt = .now
        }
        if fulfilledAppointment || isNowComplete {
            personal?.nextSeasonDate = nil
            personal?.nextSeasonDateUnknown = false
            personal?.updatedAt = .now
            let notifications = try context.fetch(FetchDescriptor<UpdateNotificationRecord>(
                predicate: #Predicate<UpdateNotificationRecord> { $0.sourceSeriesID == sourceID }
            ))
            for notification in notifications { context.delete(notification) }
        }
        series.updatedAt = .now

        var seasonsByNumber: [Int: SeasonRecord] = [:]
        for season in seasons { seasonsByNumber[season.seasonNumber] = season }
        let primaryLinkWasReused = seasons.filter { $0.sourceURL == series.sourceURL }.count > 1
        for season in seasons where season.isManualSeason != true && season.isUnverifiedSeason != true {
            let officialID = season.sourceURL.flatMap(URL.init(string:)).flatMap(HTMLMetadata.officialSeriesID(in:))
            let verifiedNumber = officialID.flatMap { metadata.confirmedSeasonNumbersByID[$0] }
                ?? (primaryLinkWasReused && season.sourceURL == series.sourceURL ? metadata.currentSeasonNumber : nil)
            let confirmedAsDifferentSeason = verifiedNumber.map { $0 != season.seasonNumber } == true
            let confirmedOutsideGroup = officialID.map(metadata.rejectedSeasonIDs.contains) == true
            if confirmedOutsideGroup || confirmedAsDifferentSeason {
                season.isUnverifiedSeason = true
                season.updatedAt = .now
            }
        }
        var episodesByNumber: [String: EpisodeRecord] = [:]
        for episode in episodes {
            let key = "\(episode.seasonNumber)#\(episode.episodeNumber)"
            if episodesByNumber[key] == nil { episodesByNumber[key] = episode }
        }

        for metadataSeason in metadata.seasons {
            let season = seasonsByNumber[metadataSeason.seasonNumber]
                ?? SeasonRecord(sourceSeriesID: sourceID, seasonNumber: metadataSeason.seasonNumber)
            if seasonsByNumber[metadataSeason.seasonNumber] == nil {
                context.insert(season)
                seasonsByNumber[metadataSeason.seasonNumber] = season
            }
            if season.title.isEmpty { season.title = metadataSeason.title ?? "第\(metadataSeason.seasonNumber)季" }
            season.episodeCount = metadataSeason.updatedEpisodeCount(existing: season.episodeCount)
            if metadataSeason.isOfficialSeason {
                season.isUnverifiedSeason = false
                season.isManualSeason = false
            }
            season.sourceURL = metadataSeason.sourceURL ?? season.sourceURL ?? series.sourceURL
            season.updatedAt = .now

            for metadataEpisode in metadataSeason.episodes {
                let key = "\(metadataSeason.seasonNumber)#\(metadataEpisode.episodeNumber)"
                let episode = episodesByNumber[key] ?? EpisodeRecord(
                    sourceVid: "\(sourceID)#s\(metadataSeason.seasonNumber)#e\(metadataEpisode.episodeNumber)",
                    sourceSeriesID: sourceID,
                    seasonNumber: metadataSeason.seasonNumber,
                    episodeNumber: metadataEpisode.episodeNumber
                )
                if episodesByNumber[key] == nil {
                    context.insert(episode)
                    episodesByNumber[key] = episode
                }
                if let title = metadataEpisode.title, !title.isEmpty { episode.title = title }
                if let webURL = metadataEpisode.webURL { episode.webURL = webURL }
            }
        }

        upsertSnapshot(
            for: sourceID, metadata: metadata,
            before: previousSeasonCounts, after: visibleSeasonCounts(Array(seasonsByNumber.values)),
            previous: previousSnapshot, in: context
        )
        do {
            try context.saveAndNotifyCloudBackup()
        } catch {
            throw MetadataRefreshError(step: "保存公开资料与季集", error: error)
        }
        if fulfilledAppointment || isNowComplete {
            UpdateNotificationService.cancelAppointment(seriesID: sourceID)
            AppointmentMetadataRefreshService.reschedule()
        }
        return .updated(issues: metadata.seasonRefreshIssues)
    }

    private static func visibleSeasonCounts(_ seasons: [SeasonRecord]) -> [Int: Int] {
        Dictionary(seasons.filter { $0.isUnverifiedSeason != true }.map {
            ($0.seasonNumber, $0.episodeCount)
        }, uniquingKeysWith: { first, _ in first })
    }

    private static func upsertSnapshot(
        for sourceID: String,
        metadata: PublicSeriesMetadata,
        before: [Int: Int],
        after: [Int: Int],
        previous: OfficialSnapshot?,
        in context: ModelContext
    ) {
        let hasHeat = metadata.officialHeatScore != nil || !(metadata.officialHeatText?.isEmpty ?? true)
        let hasSeasonCounts = !metadata.seasons.isEmpty
        guard hasHeat || hasSeasonCounts else { return }

        let unchangedHeat = metadata.officialHeatScore == nil || previous?.officialHeatScore == metadata.officialHeatScore
        let unchangedHeatText = metadata.officialHeatText?.isEmpty != false
            || previous?.officialHeatText == metadata.officialHeatText
        let changedSeasons = hasSeasonCounts && before != after
        if previous != nil, unchangedHeat, unchangedHeatText, !changedSeasons { return }

        let snapshot = OfficialSnapshot(sourceSeriesID: sourceID)
        snapshot.officialHeatScore = metadata.officialHeatScore
        snapshot.officialHeatText = metadata.officialHeatText
        if hasSeasonCounts {
            snapshot.seasonCount = after.count
            snapshot.episodeCount = SeasonCountComparison.episodeTotal(after)
            snapshot.seasonCountComparisonData = try? JSONEncoder().encode(
                SeasonCountComparison(before: before, after: after)
            )
        }
        context.insert(snapshot)
    }
}

private extension String {
    var nilIfBlankForMetadata: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
