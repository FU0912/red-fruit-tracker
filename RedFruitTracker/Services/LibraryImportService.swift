import Foundation
import SwiftData

struct SeriesImportIdentity: Equatable {
    let baseTitle: String
    let key: String
    let sourceID: String
    let inferredSeasonNumber: Int?

    var groupKey: String? {
        sourceID.hasPrefix("redfruit-group:") ? String(sourceID.dropFirst("redfruit-group:".count)) : nil
    }

    init(title: String?, fallbackURL: URL, sourceContentID: String? = nil) {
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
        in context: ModelContext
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

        let title = identity.baseTitle
        let titleDescriptor = FetchDescriptor<SeriesRecord>(
            predicate: #Predicate<SeriesRecord> { $0.title == title }
        )
        return try context.fetch(titleDescriptor).first {
            SeriesImportMatcher.matches($0, identity: identity)
        }
    }
}
