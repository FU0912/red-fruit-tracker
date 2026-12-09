import Foundation
import SwiftData

struct SeriesImportIdentity: Equatable {
    let baseTitle: String
    let key: String
    let sourceID: String
    let inferredSeasonNumber: Int?

    let groupKey: String?

    init(title: String?, fallbackURL: URL, sourceContentID: String? = nil, sourceGroupID: String? = nil) {
        let normalizedTitle = TitleNormalizer.normalize(title)
            ?? TitleNormalizer.fallback(from: fallbackURL)
            ?? fallbackURL.absoluteString
        let isCreatorPost = sourceContentID?.hasPrefix("redfruit-post:") == true
        let baseTitle = isCreatorPost
            ? normalizedTitle : TitleNormalizer.seriesTitle(normalizedTitle) ?? normalizedTitle
        let key = TitleNormalizer.seriesKey(baseTitle) ?? fallbackURL.absoluteString

        self.baseTitle = baseTitle
        self.key = key
        self.sourceID = sourceContentID ?? "redfruit-title:\(key)"
        self.groupKey = sourceGroupID
        self.inferredSeasonNumber = isCreatorPost ? nil : TitleNormalizer.seasonNumber(normalizedTitle)
    }
}

enum SeriesImportMatcher {
    static func matches(_ record: SeriesRecord, identity: SeriesImportIdentity) -> Bool {
        if record.sourceSeriesID == identity.sourceID {
            return true
        }
        if let groupKey = identity.groupKey, record.relatedIPKey == groupKey {
            return true
        }
        if record.sourceSeriesID.hasPrefix("redfruit-post:") || identity.sourceID.hasPrefix("redfruit-post:") {
            return false
        }

        return TitleNormalizer.seriesKey(record.title) == identity.key
    }
}

enum SeriesRecordLookup {
    static func existing(
        matching identity: SeriesImportIdentity,
        in context: ModelContext,
        knownSeasonIDs: Set<String> = []
    ) throws -> SeriesRecord? {
        let sourceID = identity.sourceID
        var idDescriptor = FetchDescriptor<SeriesRecord>(
            predicate: #Predicate<SeriesRecord> { $0.sourceSeriesID == sourceID }
        )
        idDescriptor.fetchLimit = 1
        if let record = try context.fetch(idDescriptor).first {
            return record
        }

        if let groupKey = identity.groupKey {
            var groupDescriptor = FetchDescriptor<SeriesRecord>(
                predicate: #Predicate<SeriesRecord> { $0.relatedIPKey == groupKey }
            )
            groupDescriptor.fetchLimit = 1
            if let record = try context.fetch(groupDescriptor).first { return record }
        }

        if !knownSeasonIDs.isEmpty {
            let seasons = try context.fetch(FetchDescriptor<SeasonRecord>())
            let matchedSeriesIDs = Set(seasons.compactMap { season -> String? in
                guard let sourceURL = season.sourceURL,
                      let url = URL(string: sourceURL),
                      let seasonID = HTMLMetadata.officialSeriesID(in: url),
                      knownSeasonIDs.contains(seasonID) else { return nil }
                return season.sourceSeriesID
            })
            if !matchedSeriesIDs.isEmpty {
                let records = try context.fetch(FetchDescriptor<SeriesRecord>())
                if let record = records.first(where: { matchedSeriesIDs.contains($0.sourceSeriesID) }) {
                    return record
                }
            }
        }

        let title = identity.baseTitle
        let titleDescriptor = FetchDescriptor<SeriesRecord>(
            predicate: #Predicate<SeriesRecord> { $0.title == title }
        )
        return try context.fetch(titleDescriptor).first {
            SeriesImportMatcher.matches($0, identity: identity)
        }
    }
}
