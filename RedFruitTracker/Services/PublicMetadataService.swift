import Foundation
import CoreFoundation
import CoreGraphics
import ImageIO

struct PublicSeriesMetadata {
    var title: String?
    var coverURL: String?
    var coverCandidates: [String]
    var intro: String?
    var tagsText: String?
    var officialRating: Double?
    var officialRatingCount: Int?
    var officialHeatScore: Double?
    var officialHeatText: String?
    var completionStatus: String?
    var onlineDate: Date?
    var originalTitle: String?
    var originalCoverURL: String?
    var originalURL: String?
    var originalRating: Double?
    var originalStatus: String?
    var seasons: [PublicSeasonMetadata]
    var seasonRefreshIssues: [String] = []
    var confirmedSeasonNumbersByID: [String: Int] = [:]
    var rejectedSeasonIDs: Set<String> = []
    var currentSeasonNumber: Int?
    var sourceContentID: String? = nil
    var sourceGroupID: String? = nil
    var nextSeasonDate: Date? = nil
    var nextSeasonDateUnknown = false
}

enum SeasonDiscoveryLimits {
    static let maximumSeasons = 100
}

enum PublicMetadataFetchMode: Sendable {
    case full
    case quickImport
}

struct CoverImageCandidate: Hashable, Sendable {
    let url: String
    let context: String
}

enum CoverURLSelector {
    static func shouldReplaceExisting(_ url: String?) -> Bool {
        guard let url = url?.lowercased(), !url.isEmpty else { return true }
        return [
            "first-frame", "first_frame", "video-frame", "video_frame",
            "snapshot", "screenshot", "video-still", "video_still", "still",
            "share-cover", "share_cover", "thumbnail", "thumb"
        ].contains { url.contains($0) }
    }

    static func ranked(
        _ candidates: [CoverImageCandidate],
        title: String? = nil
    ) -> [CoverImageCandidate] {
        var bestByURL: [String: CoverImageCandidate] = [:]

        for candidate in candidates {
            guard !candidate.url.isEmpty else { continue }
            let key = deduplicationKey(for: candidate.url)
            if let existing = bestByURL[key], score(existing, title: title) >= score(candidate, title: title) {
                continue
            }
            bestByURL[key] = candidate
        }

        return bestByURL.values.sorted { lhs, rhs in
            let leftScore = score(lhs, title: title)
            let rightScore = score(rhs, title: title)
            if leftScore != rightScore { return leftScore > rightScore }
            return lhs.url < rhs.url
        }
    }

    private static func deduplicationKey(for rawURL: String) -> String {
        guard var components = URLComponents(string: rawURL) else { return rawURL }
        let host = components.host?.lowercased() ?? ""
        if host.hasSuffix(".byteimg.com"),
           host.range(of: #"^p\d+-novel\.byteimg\.com$"#, options: .regularExpression) != nil {
            // The CDN emits the same poster through p3/p6 hosts and appends
            // resize/format transforms after `~tplv`; neither should split a
            // single poster into multiple picker candidates.
            let decodedPath = components.path.removingPercentEncoding ?? components.path
            var basePath = replacing(#"~tplv.*$"#, in: decodedPath, with: "")
            basePath = replacing(#"\.(?:jpe?g|png|webp|image)$"#, in: basePath, with: "")
            return "https://novel.byteimg.com\(basePath)"
        }
        var path = components.path
        path = replacing(#"\.(?:jpe?g|png|webp|image)$"#, in: path, with: "")
        components.path = path
        components.fragment = nil
        components.scheme = "https"
        let transformKeys: Set<String> = [
            "w", "width", "h", "height", "q", "quality", "fm", "format", "fit", "crop",
            "resize", "token", "expires", "signature", "x-oss-process", "imageMogr2"
        ]
        components.queryItems = components.queryItems?.filter {
            !transformKeys.contains($0.name.lowercased())
        }
        if components.queryItems?.isEmpty == true {
            components.query = nil
        } else {
            components.queryItems = components.queryItems?.sorted {
                ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "")
            }
        }
        return components.string ?? rawURL
    }

    static func normalizedCacheKey(for rawURL: String) -> String {
        deduplicationKey(for: rawURL)
    }

    private static func replacing(_ pattern: String, in value: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return value
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.stringByReplacingMatches(in: value, range: range, withTemplate: replacement)
    }

    static func preferred(
        _ candidates: [CoverImageCandidate],
        title: String? = nil
    ) -> CoverImageCandidate? {
        ranked(candidates, title: title).first { score($0, title: title) >= 8 }
    }

    private static func score(_ candidate: CoverImageCandidate, title: String?) -> Int {
        let value = "\(candidate.url) \(candidate.context)".lowercased()
        var result = 0

        for token in ["封面", "海报", "主角", "女主", "男主", "人物", "poster", "portrait", "cover"] {
            if value.contains(token) { result += 10 }
        }

        for token in [
            "banner", "background", "bg", "share", "logo", "icon", "lock", "empty",
            "loading", "qr", "qrcode", "sprite", "placeholder", "avatar", "emoji", "badge",
            "related", "recommend", "recommendation", "猜你喜欢", "相关推荐", "相关作品", "推荐作品",
            "first-frame", "first_frame", "video-frame", "video_frame", "snapshot", "screenshot",
            "still", "frame", ".svg", "data:image"
        ] {
            if value.contains(token) { result -= 24 }
        }

        let context = candidate.context.lowercased()
        if context.contains("share-video-cover") {
            result -= 240
        }

        if context.contains("official-current-series-cover") {
            result += 160
        }
        if context.contains("<img") { result += 2 }
        if context.contains("fetchpriority=\"high\"") || context.contains("fetchpriority='high'") {
            result += 14
        }
        if context.contains("rel=\"preload\"") && context.contains("as=\"image\"") {
            result += 28
        }
        if context.contains("json-ld") || context.contains("\"@type\":\"tvseries\"") {
            result += 24
        }
        if context.contains("og:image") { result += 4 }
        if context.contains("novel-pic") { result += 6 }
        if context.contains("width=\"160\"") && context.contains("height=\"224\"") {
            result += 8
        }

        if let title {
            let normalizedTitle = normalizedText(title)
            let altText = attribute(named: "alt", in: context)
            if let altText, !normalizedTitle.isEmpty {
                let normalizedAlt = normalizedText(altText)
                if !normalizedAlt.isEmpty,
                   normalizedAlt.contains(normalizedTitle) || normalizedTitle.contains(normalizedAlt) {
                    result += 32
                } else if !normalizedAlt.isEmpty {
                    result += 3
                }
            }
        }

        if candidate.url.range(of: #"\.(?:jpe?g|png|webp)(?:\?|$)"#, options: .regularExpression) != nil {
            result += 1
        }
        return result
    }

    private static func attribute(named name: String, in tag: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*([\\\"'])(.*?)\\1"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        guard let match = regex.firstMatch(in: tag, range: range),
              let valueRange = Range(match.range(at: 2), in: tag) else {
            return nil
        }
        return String(tag[valueRange])
    }

    private static func normalizedText(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "[\\s《》<>:：|丨_\\-]", with: "", options: .regularExpression)
    }
}

struct PublicSeasonMetadata: Sendable {
    var seasonNumber: Int
    var title: String?
    var episodeCount: Int
    var sourceURL: String?
    var episodes: [PublicEpisodeMetadata]
    var isEpisodeCountEstimated = false
    var isOfficialSeason = false

    func updatedEpisodeCount(existing: Int) -> Int {
        if isOfficialSeason { return isEpisodeCountEstimated || episodeCount <= 0 ? existing : episodeCount }
        return SeasonEpisodeCount.latest(
            existing: existing,
            reported: isEpisodeCountEstimated ? 0 : episodeCount,
            observed: max(episodeCount, episodes.map(\.episodeNumber).max() ?? 0)
        )
    }
}

enum PublicSeasonMetadataMerger {
    static func merge(primary: [PublicSeasonMetadata], supplement: [PublicSeasonMetadata]) -> [PublicSeasonMetadata] {
        var seasonsByNumber = [Int: PublicSeasonMetadata]()
        for season in supplement { seasonsByNumber[season.seasonNumber] = season }

        for preferred in primary {
            guard let fallback = seasonsByNumber[preferred.seasonNumber] else {
                seasonsByNumber[preferred.seasonNumber] = preferred
                continue
            }

            var episodesByNumber = [Int: PublicEpisodeMetadata]()
            for episode in fallback.episodes { episodesByNumber[episode.episodeNumber] = episode }
            for episode in preferred.episodes { episodesByNumber[episode.episodeNumber] = episode }

            var merged = preferred
            if merged.episodeCount <= 0 || (merged.isEpisodeCountEstimated && !fallback.isEpisodeCountEstimated && fallback.episodeCount > 0) {
                merged.episodeCount = fallback.episodeCount
                merged.isEpisodeCountEstimated = fallback.isEpisodeCountEstimated
            }
            if merged.title?.isEmpty ?? true { merged.title = fallback.title }
            if merged.sourceURL == nil { merged.sourceURL = fallback.sourceURL }
            merged.episodes = episodesByNumber.values.sorted { $0.episodeNumber < $1.episodeNumber }
            seasonsByNumber[preferred.seasonNumber] = merged
        }

        return seasonsByNumber.values.sorted { $0.seasonNumber < $1.seasonNumber }
    }
}

enum OfficialSeasonGroupVerification {
    static func accepts(
        expectedGroupID: String,
        candidateGroupID: String?,
        listedSeasonNumber: Int?,
        candidateSeasonNumber: Int,
        expectedBaseTitle: String?,
        candidateBaseTitle: String?
    ) -> Bool {
        if let candidateGroupID {
            return candidateGroupID == expectedGroupID
        }
        if let listedSeasonNumber {
            return listedSeasonNumber == candidateSeasonNumber
        }
        guard let expectedBaseKey = TitleNormalizer.seriesKey(expectedBaseTitle),
              let candidateBaseKey = TitleNormalizer.seriesKey(candidateBaseTitle) else { return false }
        return candidateBaseKey == expectedBaseKey
    }
}

struct PublicEpisodeMetadata: Sendable {
    var sourceVid: String
    var episodeNumber: Int
    var title: String?
    var webURL: String?
}

private struct OfficialSeasonPage: Sendable {
    let seriesID: String
    let groupID: String?
    let title: String
    let explicitNumber: Int?
    let season: PublicSeasonMetadata
}

enum PublicMetadataError: LocalizedError {
    case unsupportedURL
    case reservationShareIgnored
    case invalidResponse
    case httpStatus(Int)
    case noMetadata

    var errorDescription: String? {
        switch self {
        case .unsupportedURL:
            return "这个链接不是可读取的网页链接。"
        case .reservationShareIgnored:
            return "预约链接不会自动导入，请在作品详情中手动设置预约。"
        case .invalidResponse:
            return "公开页面暂时无法读取。"
        case .httpStatus(let code):
            return "官网返回 HTTP \(code)。"
        case .noMetadata:
            return "页面没有提供可识别的公开资料。"
        }
    }
}

struct MetadataRefreshError: LocalizedError {
    let step: String
    let reason: String

    init(step: String, reason: String) {
        self.step = step
        self.reason = reason
    }

    init(step: String, error: Error) {
        let details = error as NSError
        let reason = details.localizedDescription.replacingOccurrences(
            of: #"https?://[^\s]+"#, with: "[链接已省略]", options: .regularExpression
        )
        self.init(step: step, reason: "\(reason) [\(details.domain) \(details.code)]")
    }

    var errorDescription: String? { "\(step) · \(reason)" }
}

actor PublicMetadataService {
    static let shared = PublicMetadataService()
    private let loadPage: (@Sendable (URL) async throws -> String)?

    init(loadPage: (@Sendable (URL) async throws -> String)? = nil) {
        self.loadPage = loadPage
    }

    private struct CachedHTML {
        let value: String
        let expiresAt: Date
    }

    private var htmlCache: [String: CachedHTML] = [:]
    private var htmlRequests: [String: Task<String, Error>] = [:]

    func fetch(
        from url: URL,
        refresh: Bool = false,
        knownSeasonLinks: [Int: String] = [:],
        mode: PublicMetadataFetchMode = .full
    ) async throws -> PublicSeriesMetadata {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw PublicMetadataError.unsupportedURL
        }

        let html: String
        do {
            html = try await requestHTML(from: url, refresh: refresh)
        } catch {
            throw MetadataRefreshError(step: "读取作品来源", error: error)
        }
        if HTMLMetadata.isVideoReminderSharePage(in: html) {
            throw PublicMetadataError.reservationShareIgnored
        }
        if HTMLMetadata.isCreatorSharePage(in: html) {
            guard let metadata = HTMLMetadata.creatorShareMetadata(in: html, baseURL: url) else {
                throw MetadataRefreshError(
                    step: "读取作者作品",
                    reason: "分享页没有返回当前投稿的标题或作品标识，请稍后重试。"
                )
            }
            if mode == .full, let cover = metadata.coverURL {
                let key = CoverURLSelector.normalizedCacheKey(for: cover)
                _ = await ImageProbeCache.probe(urlString: cover, cacheKey: key)
                ImageProbeCache.saveSelectedCover(urlString: cover)
            }
            return metadata
        }
        let detailURL = HTMLMetadata.officialSeriesID(in: url).map(HTMLMetadata.officialDetailURL(seriesID:))
            ?? HTMLMetadata.officialDetailURL(in: html)
        var detailHTML = html
        var detailBaseURL = url
        var seasonIssues: [String] = []
        if let detailURL, Self.normalizedHTMLCacheKey(for: detailURL) != Self.normalizedHTMLCacheKey(for: url) {
            do {
                detailHTML = try await requestHTML(from: detailURL, refresh: refresh)
                detailBaseURL = detailURL
            } catch {
                seasonIssues.append(MetadataRefreshError(step: "读取官网作品详情", error: error).localizedDescription)
            }
        }

        let metadataHTML = detailHTML
        let rawTitle = HTMLMetadata.currentSeriesDetailValue(for: ["series_name", "title", "name"], in: metadataHTML)
            ?? HTMLMetadata.currentSeriesDetailValue(for: ["series_name", "title", "name"], in: html)
            ?? HTMLMetadata.value(for: ["og:title", "twitter:title"], in: metadataHTML)
            ?? HTMLMetadata.value(for: ["og:title", "twitter:title"], in: html)
            ?? HTMLMetadata.title(in: metadataHTML)
            ?? HTMLMetadata.title(in: html)
        let title = TitleNormalizer.normalize(rawTitle) ?? TitleNormalizer.fallback(from: url)
        var coverCandidates = HTMLMetadata.coverCandidates(in: metadataHTML, baseURL: detailBaseURL)
        if detailURL != nil {
            coverCandidates.append(contentsOf: HTMLMetadata.coverCandidates(in: html, baseURL: url))
        }
        let rankedCoverCandidates = CoverURLSelector.ranked(coverCandidates, title: title)
        let verifiedCoverCandidates: [VerifiedCoverCandidate]
        let coverURL: String?
        if mode == .quickImport {
            verifiedCoverCandidates = []
            coverURL = rankedCoverCandidates.first?.url
        } else {
            verifiedCoverCandidates = await PortraitCoverProbe.distinctPortraits(from: rankedCoverCandidates)
            coverURL = verifiedCoverCandidates.first?.candidate.url
        }
        if let coverURL {
            ImageProbeCache.saveSelectedCover(urlString: coverURL)
        }
        var seasons: [PublicSeasonMetadata] = []
        var rejectedSeasonIDs: Set<String> = []
        var confirmedSeasonNumbersByID: [String: Int] = [:]
        var currentSeasonNumber: Int?
        var groupedTitle: String?
        var groupID: String?
        if let current = HTMLMetadata.officialSeasonPage(in: metadataHTML, baseURL: detailBaseURL),
           HTMLMetadata.officialSeriesID(in: detailBaseURL).map({ $0 == current.seriesID }) ?? true {
            let pageSeasons = HTMLMetadata.officialDetailSeasons(in: metadataHTML, baseURL: detailBaseURL)
            if mode == .quickImport {
                groupID = current.groupID
                groupedTitle = HTMLMetadata.seasonSearchTitle(current.title) ?? title
                seasons = pageSeasons.isEmpty ? [current.season] : pageSeasons
                confirmedSeasonNumbersByID = Dictionary(seasons.compactMap { season in
                    season.sourceURL.flatMap(URL.init(string:)).flatMap(HTMLMetadata.officialSeriesID(in:))
                        .map { ($0, season.seasonNumber) }
                }, uniquingKeysWith: { first, _ in first })
                currentSeasonNumber = confirmedSeasonNumbersByID[current.seriesID] ?? current.explicitNumber
                seasonIssues.append("同组季集正在后台核对，核对完成后会自动补充到这部作品。")
            } else if let currentGroupID = current.groupID {
                groupID = currentGroupID
                let discovered = try await discoverSeasons(
                    current: current,
                    groupID: currentGroupID,
                    knownLinks: knownSeasonLinks,
                    pageSeasons: pageSeasons,
                    relatedCandidates: HTMLMetadata.relatedDramaSeasonCandidates(in: metadataHTML),
                    refresh: refresh
                )
                groupedTitle = discovered.baseTitle
                seasons = discovered.seasons
                seasonIssues += discovered.issues
                rejectedSeasonIDs = discovered.rejectedIDs
            } else if !HTMLMetadata.hasAmbiguousSeasonSuffix(current.title) || pageSeasons.count > 1 {
                seasons = pageSeasons.isEmpty ? [current.season] : pageSeasons
                seasonIssues.append("官网没有返回分组 ID，季列表依据当前详情页的同标题作品清单读取。")
                let seasonsWithoutVerifiedCounts = seasons.filter {
                    $0.episodeCount <= 0 || $0.isEpisodeCountEstimated
                }
                if !seasonsWithoutVerifiedCounts.isEmpty {
                    let seasonNumbers = seasonsWithoutVerifiedCounts
                        .map { "第\($0.seasonNumber)季" }
                        .joined(separator: "、")
                    seasonIssues.append("\(seasonNumbers)的官网集数未核实，保留本地已有集数。")
                }
            } else {
                seasonIssues.append("官网详情缺少分组和明确季号，暂未添加季数。")
            }
            confirmedSeasonNumbersByID = Dictionary(seasons.compactMap { season in
                season.sourceURL.flatMap(URL.init(string:)).flatMap(HTMLMetadata.officialSeriesID(in:))
                    .map { ($0, season.seasonNumber) }
            }, uniquingKeysWith: { first, _ in first })
            currentSeasonNumber = confirmedSeasonNumbersByID[current.seriesID]
        } else if detailURL != nil || HTMLMetadata.officialSeriesID(in: url) != nil
                    || HTMLMetadata.isVideoAnimationSharePage(in: html)
                    || ["novelquickapp.com", "hongguoduanju.com", "www.hongguoduanju.com"].contains(url.host?.lowercased() ?? "") {
            seasonIssues.append("未取得可核对的官网作品详情，季集资料保留原值。")
        } else {
            seasons = HTMLMetadata.seasons(in: metadataHTML, baseURL: detailBaseURL)
        }

        if refresh && (seasons.isEmpty || seasons.allSatisfy({ $0.episodeCount <= 0 })) {
            seasonIssues.append("读取季集资料 · 官网未返回可识别的集数。")
        }

        let metadata = PublicSeriesMetadata(
            title: groupedTitle ?? title,
            coverURL: coverURL,
            coverCandidates: mode == .quickImport
                ? Array(rankedCoverCandidates.prefix(8).map(\.url))
                : verifiedCoverCandidates.prefix(8).map(\.candidate.url),
            intro: HTMLMetadata.value(for: ["og:description", "description", "twitter:description"], in: metadataHTML)
                ?? HTMLMetadata.currentSeriesDetailValue(for: ["series_intro", "intro", "description", "abstract", "desc"], in: metadataHTML)
                ?? HTMLMetadata.value(for: ["og:description", "description", "twitter:description"], in: html)
                ?? HTMLMetadata.currentSeriesDetailValue(for: ["series_intro", "intro", "description", "abstract", "desc"], in: html),
            tagsText: HTMLMetadata.currentSeriesDetailValue(for: ["tags", "tag_list", "series_tags", "category_list", "category", "category_name", "type", "type_name", "genre", "genres", "label", "labels"], in: metadataHTML)
                ?? HTMLMetadata.value(for: ["keywords"], in: metadataHTML)
                ?? HTMLMetadata.currentSeriesDetailValue(for: ["tags", "tag_list", "series_tags", "category_list", "category", "category_name", "type", "type_name", "genre", "genres", "label", "labels"], in: html)
                ?? HTMLMetadata.value(for: ["keywords"], in: html),
            officialRating: HTMLMetadata.officialRating(in: metadataHTML)
                ?? HTMLMetadata.officialRating(in: html),
            officialRatingCount: HTMLMetadata.currentSeriesSocialInfoIntValue(for: ["rating_count", "ratingCount"], in: metadataHTML)
                ?? HTMLMetadata.currentSeriesSocialInfoIntValue(for: ["rating_count", "ratingCount"], in: html),
            officialHeatScore: HTMLMetadata.officialHeatScore(in: html, fallbackHTML: metadataHTML),
            officialHeatText: HTMLMetadata.officialHeatText(in: html, fallbackHTML: metadataHTML),
            completionStatus: HTMLMetadata.completionStatus(in: metadataHTML) ?? HTMLMetadata.completionStatus(in: html),
            onlineDate: HTMLMetadata.onlineDate(in: metadataHTML) ?? HTMLMetadata.onlineDate(in: html),
            originalTitle: HTMLMetadata.originalTitle(in: metadataHTML)
                ?? HTMLMetadata.originalTitle(in: html),
            originalCoverURL: HTMLMetadata.originalCoverURL(in: metadataHTML, baseURL: detailBaseURL)
                ?? HTMLMetadata.originalCoverURL(in: html, baseURL: url),
            originalURL: HTMLMetadata.originalURL(in: metadataHTML, baseURL: detailBaseURL)
                ?? HTMLMetadata.originalURL(in: html, baseURL: url),
            originalRating: HTMLMetadata.originalRating(in: metadataHTML)
                ?? HTMLMetadata.originalRating(in: html),
            originalStatus: HTMLMetadata.originalStatus(in: metadataHTML)
                ?? HTMLMetadata.originalStatus(in: html),
            seasons: seasons,
            seasonRefreshIssues: seasonIssues,
            confirmedSeasonNumbersByID: confirmedSeasonNumbersByID,
            rejectedSeasonIDs: rejectedSeasonIDs,
            currentSeasonNumber: currentSeasonNumber,
            sourceGroupID: groupID
        )

        guard rawTitle != nil
            || metadata.coverURL != nil
            || metadata.intro != nil
            || metadata.tagsText != nil
            || !metadata.seasons.isEmpty else {
            throw MetadataRefreshError(step: "解析公开资料", error: PublicMetadataError.noMetadata)
        }
        return metadata
    }

    private func discoverSeasons(
        current: OfficialSeasonPage,
        groupID: String,
        knownLinks: [Int: String],
        pageSeasons: [PublicSeasonMetadata],
        relatedCandidates: [String: Int],
        refresh: Bool
    ) async throws -> (seasons: [PublicSeasonMetadata], baseTitle: String?, issues: [String], rejectedIDs: Set<String>) {
        let baseTitle = HTMLMetadata.seasonSearchTitle(current.title)
        var candidates: [String: Int] = [:]
        var issues: [String] = []
        var storedSeasonNumbers: [String: Int] = [:]
        for (number, link) in knownLinks {
            if let url = URL(string: link), let id = HTMLMetadata.officialSeriesID(in: url), id != current.seriesID {
                candidates[id] = number
                storedSeasonNumbers[id] = number
            }
        }
        let pageCandidates = Dictionary(pageSeasons.compactMap { season -> (String, Int)? in
            guard let sourceURL = season.sourceURL,
                  let url = URL(string: sourceURL),
                  let id = HTMLMetadata.officialSeriesID(in: url),
                  id != current.seriesID else { return nil }
            return (id, season.seasonNumber)
        }, uniquingKeysWith: { first, _ in first })
        var recommendedIDs = Set(relatedCandidates.keys).subtracting([current.seriesID])
        for (id, number) in relatedCandidates where id != current.seriesID && candidates[id] == nil
            && (number > 0 || (current.explicitNumber ?? 1) > 1) {
            candidates[id] = number
        }
        for (id, number) in pageCandidates {
            candidates[id] = number
        }

        if let baseTitle {
            var usePublicSearchPage = false
            do {
                let firstPage: (matches: [String: Int], hasMore: Bool, totalPages: Int)
                do {
                    firstPage = try await searchSeasons(query: baseTitle, baseTitle: baseTitle, page: 1, refresh: refresh)
                } catch PublicMetadataError.httpStatus(444) {
                    usePublicSearchPage = true
                    firstPage = try await searchSeasons(
                        query: baseTitle, baseTitle: baseTitle, page: 1, refresh: refresh, usePublicPage: true
                    )
                }
                for (id, number) in firstPage.matches where id != current.seriesID {
                    candidates[id] = number
                }
                let pageLimit = min(max(firstPage.totalPages, 1), SeasonDiscoveryLimits.maximumSeasons)
                if firstPage.totalPages > pageLimit || (pageLimit == 1 && firstPage.hasMore) {
                    issues.append("官网搜索结果超出本次可核对范围，季数清单可能不完整。")
                }
                if pageLimit > 1 {
                    let usesPublicPage = usePublicSearchPage
                    for start in stride(from: 2, through: pageLimit, by: 4) {
                        try Task.checkCancellation()
                        let pageRange = start...min(start + 3, pageLimit)
                        let pages = await withTaskGroup(of: (Int, [String: Int]?, String?).self) { group in
                            for page in pageRange {
                                group.addTask {
                                    do {
                                        let result = try await self.searchSeasons(
                                            query: baseTitle, baseTitle: baseTitle, page: page,
                                            refresh: refresh, usePublicPage: usesPublicPage
                                        )
                                        return (page, result.matches, nil)
                                    } catch {
                                        return (page, nil, MetadataRefreshError(
                                            step: "查找同剧各季（第 \(page) 页）", error: error
                                        ).localizedDescription)
                                    }
                                }
                            }
                            var collected: [(Int, [String: Int]?, String?)] = []
                            for await result in group { collected.append(result) }
                            return collected
                        }
                        for (_, matches, issue) in pages.sorted(by: { $0.0 < $1.0 }) {
                            if let matches {
                                for (id, number) in matches where id != current.seriesID {
                                    candidates[id] = number
                                }
                            }
                            if let issue { issues.append(issue) }
                        }
                    }
                }
            } catch {
                try Task.checkCancellation()
                issues.append(MetadataRefreshError(step: "查找同剧各季（第 1 页）", error: error).localizedDescription)
            }
            for (id, number) in pageCandidates {
                candidates[id] = number
            }
            let currentNumber = current.explicitNumber
                ?? HTMLMetadata.numberOfSeason(title: current.title, baseTitle: baseTitle) ?? 1
            let foundNumbers = Set(candidates.values).union([currentNumber])
            let missing = (1...max(1, foundNumbers.max() ?? 1)).filter { !foundNumbers.contains($0) }
            for number in missing.prefix(SeasonDiscoveryLimits.maximumSeasons - 1) {
                try Task.checkCancellation()
                for suffix in ["第\(number)季", String(number)] {
                    do {
                        let result = try await searchSeasons(
                            query: baseTitle + suffix, baseTitle: baseTitle, page: 1,
                            refresh: refresh, usePublicPage: usePublicSearchPage
                        )
                        let matches = result.matches.filter { $0.key != current.seriesID && $0.value == number }
                        for (id, number) in matches { candidates[id] = number }
                        if !matches.isEmpty { break }
                    } catch {
                        try Task.checkCancellation()
                        issues.append(MetadataRefreshError(step: "补查第 \(number) 季", error: error).localizedDescription)
                        break
                    }
                }
            }
            if missing.count >= SeasonDiscoveryLimits.maximumSeasons {
                issues.append("待补查的季号较多，部分缺号尚未核对。")
            }
        }

        let verifiedLocalNumbers = storedSeasonNumbers
        var visited = Set([current.seriesID])
        var verified: [PublicSeasonMetadata] = []
        var rejectedIDs: Set<String> = []
        let verificationLimit = SeasonDiscoveryLimits.maximumSeasons
        typealias CheckedSeason = (number: Int, id: String, season: PublicSeasonMetadata?, issue: String?, related: [String: Int])
        while visited.count <= verificationLimit {
            try Task.checkCancellation()
            let pending = candidates.filter { !visited.contains($0.key) }
                .sorted { ($0.value == 0 ? Int.max : $0.value, $0.key) < ($1.value == 0 ? Int.max : $1.value, $1.key) }
                .prefix(min(4, verificationLimit + 1 - visited.count))
            guard !pending.isEmpty else { break }
            visited.formUnion(pending.map(\.key))
            let recommendedInBatch = recommendedIDs
            let results = await withTaskGroup(of: CheckedSeason.self) { group in
                for (id, number) in pending {
                    group.addTask {
                        do {
                            let url = HTMLMetadata.officialDetailURL(seriesID: id)
                            let html = try await self.requestHTML(from: url, refresh: refresh)
                            guard let page = HTMLMetadata.officialSeasonPage(in: html, baseURL: url), page.seriesID == id else {
                                throw PublicMetadataError.noMetadata
                            }
                            if let actualGroupID = page.groupID, actualGroupID != groupID {
                                return (number, id, nil, nil, [:])
                            }
                            let sameGroup = page.groupID == groupID
                            if recommendedInBatch.contains(id), !sameGroup, pageCandidates[id] == nil {
                                return (number, id, nil, "", [:])
                            }
                            let related = sameGroup ? HTMLMetadata.relatedDramaSeasonCandidates(in: html) : [:]
                            let titleNumber = baseTitle.flatMap { HTMLMetadata.numberOfSeason(title: page.title, baseTitle: $0) }
                            // The first season can be unnumbered even when sequels use a different title.
                            let unnumberedFirst = sameGroup && recommendedInBatch.contains(id) && current.explicitNumber == 2
                                && !HTMLMetadata.hasAmbiguousSeasonSuffix(page.title) && related[current.seriesID] != nil ? 1 : nil
                            guard let confirmedNumber = page.explicitNumber ?? titleNumber
                                ?? pageCandidates[id] ?? (sameGroup ? verifiedLocalNumbers[id] : nil)
                                ?? unnumberedFirst else {
                                return (number, id, nil, "同剧作品 ID \(id) 缺少可核对的季号。", related)
                            }
                            guard OfficialSeasonGroupVerification.accepts(
                                expectedGroupID: groupID,
                                candidateGroupID: page.groupID,
                                listedSeasonNumber: pageCandidates[id],
                                candidateSeasonNumber: confirmedNumber,
                                expectedBaseTitle: baseTitle,
                                candidateBaseTitle: HTMLMetadata.seasonSearchTitle(page.title)
                            ) else {
                                if page.groupID != nil {
                                    return (number, id, nil, nil, [:])
                                }
                                return (number, id, nil, "同剧作品 ID \(id) 缺少分组信息，且不在相同标题季列表中。", [:])
                            }
                            var season = page.season
                            season.seasonNumber = confirmedNumber
                            season.title = confirmedNumber == 1 ? page.title : "第\(confirmedNumber)季"
                            guard season.episodeCount > 0, !season.isEpisodeCountEstimated else {
                                return (confirmedNumber, id, season, "读取第 \(confirmedNumber) 季详情 · 官网未返回集数（作品 ID \(id)）。", related)
                            }
                            return (confirmedNumber, id, season, nil, related)
                        } catch {
                            let stage = "读取第 \(number) 季详情（作品 ID \(id)）"
                            return (number, id, nil, MetadataRefreshError(step: stage, error: error).localizedDescription, [:])
                        }
                    }
                }
                var results: [CheckedSeason] = []
                for await result in group { results.append(result) }
                return results
            }
            for result in results.sorted(by: { ($0.number, $0.id) < ($1.number, $1.id) }) {
                if let season = result.season { verified.append(season) }
                if let issue = result.issue, !issue.isEmpty { issues.append(issue) }
                if result.season == nil && result.issue == nil { rejectedIDs.insert(result.id) }
                for (id, number) in result.related where number > 0 && !visited.contains(id) && candidates[id] == nil {
                    candidates[id] = number
                    recommendedIDs.insert(id)
                }
            }
        }
        if candidates.keys.contains(where: { !visited.contains($0) }) {
            issues.append("官网关联作品超出本次核对范围，季数清单可能不完整。")
        }
        try Task.checkCancellation()
        var primary = current.season
        // A bare numeric suffix is only interpreted as a season once another
        // detail page confirms that the works share the same official group.
        let confirmedBaseTitle = verified.isEmpty ? nil : baseTitle
        if current.explicitNumber == nil, let confirmedBaseTitle,
           let number = HTMLMetadata.numberOfSeason(title: current.title, baseTitle: confirmedBaseTitle) {
            primary.seasonNumber = number
            primary.title = "第\(number)季"
        }
        var seasons: [PublicSeasonMetadata] = []
        let canPlacePrimary = current.explicitNumber != nil
            || !HTMLMetadata.hasAmbiguousSeasonSuffix(current.title) || confirmedBaseTitle != nil
        if canPlacePrimary {
            seasons.append(primary)
            if primary.episodeCount == 0 || primary.isEpisodeCountEstimated {
                issues.append("读取第 \(primary.seasonNumber) 季详情 · 官网未返回集数（作品 ID \(current.seriesID)）。")
            }
        } else {
            issues.append("当前作品标题带数字，官网缺少可核对的季号。")
        }
        for (number, matches) in Dictionary(grouping: verified, by: \.seasonNumber).sorted(by: { $0.key < $1.key }) {
            if canPlacePrimary && number == primary.seasonNumber {
                issues.append("第 \(number) 季有多个官网候选，采用当前链接的作品。")
            } else if matches.count == 1 {
                seasons += matches
            } else {
                issues.append("第 \(number) 季有多个官网候选，暂未合并。")
            }
        }
        let numbers = Set(seasons.map(\.seasonNumber))
        let missing = (1...(numbers.max() ?? 1)).filter { !numbers.contains($0) }
        if !missing.isEmpty {
            issues.append("官网尚未核实季号 \(missing.map(String.init).joined(separator: "、"))。")
        }
        let firstSeason = seasons.first { $0.seasonNumber == 1 && $0.sourceURL != current.season.sourceURL }
        let firstSeasonTitle = (firstSeason?.title).flatMap { HTMLMetadata.seasonSearchTitle($0) }
        return (seasons.sorted { $0.seasonNumber < $1.seasonNumber }, firstSeasonTitle ?? confirmedBaseTitle, issues, rejectedIDs)
    }

    private func searchSeasons(query: String, baseTitle: String, page: Int, refresh: Bool, usePublicPage: Bool = false) async throws
        -> (matches: [String: Int], hasMore: Bool, totalPages: Int) {
        var url = URLComponents(string: "https://hongguoduanju.com/api/search/result")!
        if usePublicPage {
            var segmentCharacters = CharacterSet.urlPathAllowed
            segmentCharacters.remove(charactersIn: "/%")
            guard let keyword = query.addingPercentEncoding(withAllowedCharacters: segmentCharacters) else {
                throw PublicMetadataError.unsupportedURL
            }
            url.percentEncodedPath = "/search/" + keyword
        } else {
            url.queryItems = [URLQueryItem(name: "query", value: query)]
        }
        if page > 1 {
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "page", value: String(page))]
        }
        guard let searchURL = url.url else { throw PublicMetadataError.unsupportedURL }
        let body: String
        if let loadPage {
            body = try await loadPage(searchURL)
        } else if usePublicPage {
            body = try await OfficialSeasonSearchPage.read(searchURL)
        } else {
            body = try await requestHTML(from: searchURL, refresh: refresh)
        }
        return try HTMLMetadata.seasonSearchMatches(in: body, baseTitle: baseTitle, sameTitleOnly: usePublicPage)
    }

    private func requestHTML(from url: URL, refresh: Bool) async throws -> String {
        if let loadPage { return try await loadPage(url) }
        let cacheKey = Self.normalizedHTMLCacheKey(for: url)
        if !refresh, let cached = htmlCache[cacheKey], cached.expiresAt > .now {
            return cached.value
        }

        let requestKey = refresh ? "refresh:\(cacheKey)" : cacheKey
        if let request = htmlRequests[requestKey] {
            return try await request.value
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        if refresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        if url.host == "hongguoduanju.com", url.path == "/api/search/result" {
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }

        let htmlRequest = Task {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw PublicMetadataError.invalidResponse
            }
            guard 200..<300 ~= httpResponse.statusCode else {
                throw PublicMetadataError.httpStatus(httpResponse.statusCode)
            }
            return String(decoding: data, as: UTF8.self)
        }
        htmlRequests[requestKey] = htmlRequest

        do {
            let html = try await htmlRequest.value
            htmlRequests[requestKey] = nil
            htmlCache[cacheKey] = CachedHTML(value: html, expiresAt: .now.addingTimeInterval(10 * 60))
            if htmlCache.count > 96,
               let oldestKey = htmlCache.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                htmlCache[oldestKey] = nil
            }
            return html
        } catch {
            htmlRequests[requestKey] = nil
            throw error
        }
    }

    private static func normalizedHTMLCacheKey(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        components.queryItems = components.queryItems?.sorted {
            ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "")
        }
        return components.string ?? url.absoluteString
    }
}

private enum PortraitCoverProbe {
    private static let maximumCandidates = 16
    private static let maximumConcurrentRequests = 4

    static func distinctPortraits(from candidates: [CoverImageCandidate]) async -> [VerifiedCoverCandidate] {
        let candidatesToInspect = Array(candidates.prefix(maximumCandidates))
        let inspected = await withTaskGroup(of: (Int, VerifiedCoverCandidate?).self) { group in
            var nextIndex = 0
            let initialCount = min(maximumConcurrentRequests, candidatesToInspect.count)
            while nextIndex < initialCount {
                let index = nextIndex
                let candidate = candidatesToInspect[index]
                group.addTask {
                    (index, await inspect(candidate))
                }
                nextIndex += 1
            }

            var values: [(Int, VerifiedCoverCandidate)] = []
            for await (index, result) in group {
                if let result { values.append((index, result)) }
                if nextIndex < candidatesToInspect.count {
                    let newIndex = nextIndex
                    let candidate = candidatesToInspect[newIndex]
                    group.addTask {
                        (newIndex, await inspect(candidate))
                    }
                    nextIndex += 1
                }
            }
            return values.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return CoverCandidateDeduplicator.uniquePortraits(inspected, limit: 8)
    }

    private static func inspect(_ candidate: CoverImageCandidate) async -> VerifiedCoverCandidate? {
        let cacheKey = CoverURLSelector.normalizedCacheKey(for: candidate.url)
        if let cached = ImageProbeCache.value(for: cacheKey) {
            guard let cached,
                  cached.height > cached.width,
                  let fingerprint = cached.fingerprint else { return nil }
            return VerifiedCoverCandidate(
                candidate: candidate,
                width: cached.width,
                height: cached.height,
                fingerprint: fingerprint
            )
        }

        let metadata = await ImageProbeCache.probe(urlString: candidate.url, cacheKey: cacheKey)
        guard let metadata,
              metadata.height > metadata.width,
              let fingerprint = metadata.fingerprint else { return nil }
        return VerifiedCoverCandidate(
            candidate: candidate,
            width: metadata.width,
            height: metadata.height,
            fingerprint: fingerprint
        )
    }
}

private struct ImageProbeMetadata: Sendable {
    let width: Int
    let height: Int
    let fingerprint: UInt64?
}

private final class ImageProbeCacheEntry: NSObject {
    let metadata: ImageProbeMetadata?
    let expiresAt: Date

    init(metadata: ImageProbeMetadata?, expiresAt: Date) {
        self.metadata = metadata
        self.expiresAt = expiresAt
    }
}

private actor ImageProbeRequestLimiter {
    static let shared = ImageProbeRequestLimiter()

    private let maximumConcurrentRequests = 4
    private var activeRequests = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var requestsByKey: [String: Task<ImageProbeMetadata?, Never>] = [:]

    func metadata(
        for key: String,
        operation: @escaping @Sendable () async -> ImageProbeMetadata?
    ) async -> ImageProbeMetadata? {
        if let request = requestsByKey[key] { return await request.value }
        let request = Task { await withPermit(operation) }
        requestsByKey[key] = request
        let value = await request.value
        requestsByKey[key] = nil
        return value
    }

    func withPermit<Value: Sendable>(_ operation: @Sendable () async -> Value) async -> Value {
        await acquire()
        let value = await operation()
        release()
        return value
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
            activeRequests -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

private enum ImageProbeCache {
    private static let cache: NSCache<NSString, ImageProbeCacheEntry> = {
        let cache = NSCache<NSString, ImageProbeCacheEntry>()
        cache.countLimit = 256
        return cache
    }()

    private static let downloadedPortraits: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static func saveSelectedCover(urlString: String) {
        let key = CoverURLSelector.normalizedCacheKey(for: urlString) as NSString
        guard let data = downloadedPortraits.object(forKey: key) else { return }
        CoverDiskCache.save(data as Data, for: urlString)
    }

    static func value(for key: String) -> ImageProbeMetadata?? {
        guard let entry = cache.object(forKey: key as NSString), entry.expiresAt > .now else {
            return nil
        }
        return .some(entry.metadata)
    }

    static func probe(urlString: String, cacheKey: String) async -> ImageProbeMetadata? {
        if let cached = value(for: cacheKey) {
            return cached
        }
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        request.setValue("image/jpeg,image/png,image/webp,image/*;q=0.8", forHTTPHeaderField: "Accept")

        let imageRequest = request
        let metadata = await ImageProbeRequestLimiter.shared.metadata(for: cacheKey) {
            await loadMetadata(for: imageRequest, cacheKey: cacheKey)
        }

        let lifetime: TimeInterval = metadata == nil ? 15 * 60 : 6 * 60 * 60
        cache.setObject(
            ImageProbeCacheEntry(metadata: metadata, expiresAt: .now.addingTimeInterval(lifetime)),
            forKey: cacheKey as NSString
        )
        return metadata
    }

    private static func loadMetadata(for request: URLRequest, cacheKey: String) async -> ImageProbeMetadata? {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              data.count <= 12_000_000,
              let httpResponse = response as? HTTPURLResponse,
              200..<400 ~= httpResponse.statusCode,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
            return nil
        }

        let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 32
            ] as CFDictionary
        )
        let fingerprint = image.flatMap(CoverImageFingerprint.hash(image:))
        if height.intValue > width.intValue, fingerprint != nil,
           CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete {
            downloadedPortraits.setObject(data as NSData, forKey: cacheKey as NSString, cost: data.count)
        }
        return ImageProbeMetadata(width: width.intValue, height: height.intValue, fingerprint: fingerprint)
    }
}

struct VerifiedCoverCandidate: Sendable {
    let candidate: CoverImageCandidate
    let width: Int
    let height: Int
    let fingerprint: UInt64
}

enum CoverCandidateDeduplicator {
    static func uniquePortraits(_ candidates: [VerifiedCoverCandidate], limit: Int = 8) -> [VerifiedCoverCandidate] {
        var fingerprints: [UInt64] = []
        var result: [VerifiedCoverCandidate] = []
        for candidate in candidates where candidate.height > candidate.width {
            guard !fingerprints.contains(where: { CoverImageFingerprint.isDuplicate($0, candidate.fingerprint) }) else {
                continue
            }
            fingerprints.append(candidate.fingerprint)
            result.append(candidate)
            if result.count == limit { break }
        }
        return result
    }
}

enum CoverImageFingerprint {
    static func hash(image: CGImage) -> UInt64? {
        var grayscale = [UInt8](repeating: 0, count: 64)
        let rendered = grayscale.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: 8,
                height: 8,
                bitsPerComponent: 8,
                bytesPerRow: 8,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            return true
        }
        guard rendered else { return nil }
        return hash(grayscaleSamples: grayscale)
    }

    static func hash(grayscaleSamples: [UInt8]) -> UInt64? {
        guard grayscaleSamples.count == 64 else { return nil }
        let threshold = grayscaleSamples.sorted()[32]
        return grayscaleSamples.reduce(UInt64(0)) { result, value in
            (result << 1) | (value >= threshold ? 1 : 0)
        }
    }

    static func isDuplicate(_ lhs: UInt64, _ rhs: UInt64) -> Bool {
        (lhs ^ rhs).nonzeroBitCount <= 5
    }
}

enum CoverImageOrientation: Sendable, Equatable {
    case portrait
    case landscape
    case unknown
}

enum CoverImageProbe {
    static func orientation(urlString: String) async -> CoverImageOrientation {
        let key = CoverURLSelector.normalizedCacheKey(for: urlString)
        guard let metadata = await ImageProbeCache.probe(urlString: urlString, cacheKey: key) else {
            return .unknown
        }
        if Double(metadata.height) > Double(metadata.width) * 1.05 { return .portrait }
        if Double(metadata.width) > Double(metadata.height) * 1.05 { return .landscape }
        return .unknown
    }

    static func isPortrait(urlString: String) async -> Bool {
        await orientation(urlString: urlString) == .portrait
    }
}

enum HTMLMetadata {
    static func isCreatorSharePage(in html: String) -> Bool {
        guard let loader = routerData(in: html)?["loaderData"] as? [String: Any] else { return false }
        return loader["video-pugc-share_page"] != nil
    }

    static func creatorShareMetadata(in html: String, baseURL: URL) -> PublicSeriesMetadata? {
        let routeName = "video-pugc-share_page"
        guard let loader = routerData(in: html)?["loaderData"] as? [String: Any],
              let route = loader[routeName] as? [String: Any] else { return nil }
        let initialData = route["pageData"] as? [String: Any] ?? [:]
        let page = initialData["series_data"] != nil
            ? initialData : streamedPageData(in: html, routeName: routeName) ?? initialData
        guard let detail = page["series_data"] as? [String: Any],
              let rawTitle = firstScalarText(for: ["title", "series_title", "series_name"], in: detail),
              let title = TitleNormalizer.normalize(rawTitle),
              !["红果", "红果短剧", "红果漫剧"].contains(title),
              let videoID = creatorVideoID(in: html, baseURL: baseURL) else { return nil }

        let pugc = page["pugc_data"] as? [String: Any] ?? [:]
        let author = pugc["author"] as? [String: Any] ?? [:]
        let nickname = firstScalarText(for: ["nickname"], in: author)
        let caption = firstScalarText(for: ["series_intro", "description", "desc"], in: detail)
            ?? value(for: ["og:description", "description"], in: html)
        let intro = [caption, nickname.map { "作者　\($0)" }]
            .compactMap { $0 }.joined(separator: "\n")

        var covers = [firstScalarText(for: ["series_cover"], in: detail)].compactMap { $0 }
        covers += detail["series_cover_fallback"] as? [String] ?? []
        if covers.isEmpty, let cover = value(for: ["og:image"], in: html) { covers.append(cover) }
        var seen = Set<String>()
        let coverURLs = covers.compactMap { raw -> String? in
            guard let url = URL(string: unescape(raw), relativeTo: baseURL)?.absoluteURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil,
                  seen.insert(url.absoluteString).inserted else { return nil }
            return url.absoluteString
        }
        return PublicSeriesMetadata(
            title: title, coverURL: coverURLs.first, coverCandidates: coverURLs,
            intro: intro, tagsText: "作者作品",
            officialRating: nil, officialRatingCount: nil,
            officialHeatScore: nil, officialHeatText: nil,
            completionStatus: nil, onlineDate: nil,
            originalTitle: nil, originalCoverURL: nil, originalURL: nil,
            originalRating: nil, originalStatus: nil, seasons: [],
            sourceContentID: "redfruit-post:\(videoID)"
        )
    }

    private static func creatorVideoID(in html: String, baseURL: URL) -> String? {
        if let id = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "video_id" })?.value,
           isOfficialSeriesID(id) { return id }
        guard let regex = try? NSRegularExpression(
            pattern: #"["']video_id["']\s*:\s*["']?(\d{10,24})["']?"#
        ), let match = regex.firstMatch(
            in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)
        ), let range = Range(match.range(at: 1), in: html) else { return nil }
        return String(html[range])
    }

    private static func streamedPageData(in html: String, routeName: String, field: String = "pageData") -> [String: Any]? {
        guard let regex = try? NSRegularExpression(
            pattern: #"<script\b[^>]*\bdata-fn-args\s*=[^>]*>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return nil }
        for match in regex.matches(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let tag = String(html[range])
            guard attribute(named: "data-fn-name", in: tag) == "r",
                  let raw = attribute(named: "data-fn-args", in: tag),
                  let data = unescape(raw).data(using: .utf8),
                  let args = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  args.count == 3,
                  args[0] as? String == routeName,
                  args[1] as? String == field,
                  let page = args[2] as? [String: Any] else { continue }
            return page
        }
        return nil
    }

    private static let originalTitleKeys = [
        "original_title", "book_name", "novel_name", "novel_title", "source_title",
        "bookName", "novelName", "novelTitle", "sourceTitle"
    ]
    private static let originalCoverKeys = [
        "original_cover", "book_cover", "novel_cover", "source_cover",
        "bookCover", "novelCover", "sourceCover"
    ]
    private static let originalURLKeys = [
        "original_url", "book_url", "novel_url", "source_url",
        "bookUrl", "novelUrl", "sourceUrl"
    ]
    private static let originalRatingKeys = [
        "original_rating", "book_rating", "novel_rating", "book_score", "novel_score",
        "bookRating", "novelRating", "bookScore", "novelScore"
    ]
    private static let originalStatusKeys = [
        "original_status", "book_status", "novel_status", "serial_status",
        "bookStatus", "novelStatus", "serialStatus"
    ]

    static func originalTitle(in html: String) -> String? {
        currentSeriesDetailValue(for: originalTitleKeys, in: html)
            ?? value(for: ["og:novel:book_name", "og:novel:title", "og:novel:name"] + originalTitleKeys, in: html)
    }

    static func originalCoverURL(in html: String, baseURL: URL) -> String? {
        let value = currentSeriesDetailValue(for: originalCoverKeys, in: html)
            ?? value(for: ["og:novel:image", "og:novel:cover"] + originalCoverKeys, in: html)
        return value.flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL.absoluteString }
    }

    static func originalURL(in html: String, baseURL: URL) -> String? {
        let value = currentSeriesDetailValue(for: originalURLKeys, in: html)
            ?? value(for: ["og:novel:read_url", "og:novel:url"] + originalURLKeys, in: html)
        return value.flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL.absoluteString }
    }

    static func originalRating(in html: String) -> Double? {
        currentSeriesSocialInfoDecimalValue(for: originalRatingKeys, in: html)
            ?? currentSeriesDetailDecimalValue(for: originalRatingKeys, in: html)
            ?? decimalValue(for: ["og:novel:rating", "og:novel:score"] + originalRatingKeys, in: html)
    }

    static func originalStatus(in html: String) -> String? {
        currentSeriesDetailValue(for: originalStatusKeys, in: html)
            ?? value(for: ["og:novel:status"] + originalStatusKeys, in: html)
    }

    static func officialDetailURL(in html: String) -> URL? {
        guard !isCreatorSharePage(in: html) else { return nil }
        if let loader = routerData(in: html)?["loaderData"] as? [String: Any],
           let page = loader["video-detail-share_page"] as? [String: Any],
           let params = page["rpcRequestParams"] as? [String: Any],
           let id = firstScalarText(for: ["series_id"], in: params), isOfficialSeriesID(id) {
            return officialDetailURL(seriesID: id)
        }
        if let detail = currentSeriesDetail(in: html),
           let id = firstScalarText(for: ["series_id", "book_id", "video_id"], in: detail),
           isOfficialSeriesID(id) {
            return officialDetailURL(seriesID: id)
        }
        let patterns = [
            #"[\"']video_id[\"']\s*:\s*[\"']?(\d{10,})[\"']?"#,
            #"video_id%22%3A%22(\d{10,})%22"#
        ]

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            guard let match = regex.firstMatch(in: html, range: range),
                  let valueRange = Range(match.range(at: 1), in: html) else {
                continue
            }
            return officialDetailURL(seriesID: String(html[valueRange]))
        }
        return nil
    }

    static func officialDetailURL(seriesID: String) -> URL {
        var components = URLComponents(string: "https://hongguoduanju.com/detail")!
        components.queryItems = [URLQueryItem(name: "series_id", value: seriesID)]
        return components.url!
    }

    static func officialSeriesID(in url: URL) -> String? {
        guard ["hongguoduanju.com", "www.hongguoduanju.com"].contains(url.host?.lowercased() ?? ""),
              url.path == "/detail",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "series_id" })?.value,
              isOfficialSeriesID(id) else { return nil }
        return id
    }

    private static func isOfficialSeriesID(_ id: String) -> Bool {
        id.range(of: #"^[0-9]{10,24}$"#, options: .regularExpression) != nil
    }

    fileprivate static func officialSeasonPage(in html: String, baseURL: URL) -> OfficialSeasonPage? {
        guard let detail = routerData(in: html).flatMap({ $0["loaderData"] as? [String: Any] })
                .flatMap({ $0["detail_page"] as? [String: Any] })?["seriesDetail"] as? [String: Any],
              let id = firstScalarText(for: ["series_id"], in: detail), isOfficialSeriesID(id),
              let title = firstScalarText(for: ["series_name", "title"], in: detail),
              var season = currentSeriesSeason(in: html, baseURL: baseURL, allowUnknownCount: true) else { return nil }
        let group = value(for: "season_info", in: detail) as? [String: Any] ?? [:]
        let groupID = firstScalarText(for: ["series_group_id"], in: group)
            .flatMap { isOfficialSeriesID($0) ? $0 : nil }
        let explicitNumber = intValue(for: ["season_number"], in: group)
            .flatMap { (1...999).contains($0) ? $0 : nil } ?? explicitSeasonNumber(in: title)
        season.seasonNumber = explicitNumber ?? 1
        season.title = "第\(season.seasonNumber)季"
        season.sourceURL = officialDetailURL(seriesID: id).absoluteString
        season.isOfficialSeason = true
        return OfficialSeasonPage(seriesID: id, groupID: groupID, title: title, explicitNumber: explicitNumber, season: season)
    }

    static func seasonSearchTitle(_ title: String) -> String? {
        guard let title = TitleNormalizer.seriesTitle(seasonSpelling(title)) else { return nil }
        let withoutNumber = title.replacingOccurrences(of: #"\s*(?<![0-9])[0-9]{1,3}$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return withoutNumber.count >= 3 ? withoutNumber : title
    }

    static func numberOfSeason(title: String, baseTitle: String) -> Int? {
        let title = seasonSpelling(title)
        guard let key = TitleNormalizer.seriesKey(title), let baseKey = TitleNormalizer.seriesKey(baseTitle) else { return nil }
        if key == baseKey {
            return explicitSeasonNumber(in: title) ?? 1
        }
        guard key.hasPrefix(baseKey) else { return nil }
        if let number = explicitSeasonNumber(in: title) { return number }
        guard let number = Int(key.dropFirst(baseKey.count)), (1...999).contains(number) else { return nil }
        return number
    }

    static func hasAmbiguousSeasonSuffix(_ title: String) -> Bool {
        guard explicitSeasonNumber(in: title) == nil, let base = seasonSearchTitle(title),
              let number = numberOfSeason(title: title, baseTitle: base) else { return false }
        return number > 1
    }

    private static func explicitSeasonNumber(in title: String) -> Int? {
        guard let title = TitleNormalizer.normalize(seasonSpelling(title)),
              let suffix = title.range(
                of: #"(?:第\s*)?(?:[0-9]{1,3}|[一二三四五六七八九十百零〇两]+)\s*季$|(?:\bseason\s*|\bs)[0-9]{1,3}$"#,
                options: [.regularExpression, .caseInsensitive]
              ),
              let number = firstSeasonNumber(in: String(title[suffix])),
              (1...999).contains(number) else { return nil }
        return number
    }

    private static func seasonSpelling(_ title: String) -> String {
        title.replacingOccurrences(
            of: #"(第\s*[0-9一二三四五六七八九十百零〇两]+\s*)部$"#, with: "$1季", options: .regularExpression
        )
    }

    static func seasonSearchMatches(in body: String, baseTitle: String, sameTitleOnly: Bool = false) throws
        -> (matches: [String: Int], hasMore: Bool, totalPages: Int) {
        guard let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let rows = json["searchList"] as? [[String: Any]] else { throw PublicMetadataError.invalidResponse }
        var matches: [String: Int] = [:]
        for row in rows {
            guard let video = row["video_data"] as? [String: Any],
                  let id = firstScalarText(for: ["series_id"], in: video), isOfficialSeriesID(id),
                  let title = firstScalarText(for: ["series_title", "series_name", "title"], in: video)
                    ?? firstScalarText(for: ["name"], in: row),
                  let number = numberOfSeason(title: title, baseTitle: baseTitle)
                    ?? (sameTitleOnly ? nil : explicitSeasonNumber(in: title)) else { continue }
            matches[id] = number
        }
        let numberedPagesRemain = (json["pageNum"] as? Int ?? 0) < (json["totalPages"] as? Int ?? 0)
        return (
            matches,
            json["hasMore"] as? Bool ?? numberedPagesRemain,
            json["totalPages"] as? Int ?? ((json["hasMore"] as? Bool == true) ? 2 : 1)
        )
    }

    static func currentSeriesDetailValue(for keys: [String], in html: String) -> String? {
        guard let detail = currentSeriesDetail(in: html) else { return nil }

        for key in keys {
            if let value = value(for: key, in: detail), let text = scalarText(value) {
                return text
            }
        }
        return nil
    }

    static func currentSeriesDetailDecimalValue(for keys: [String], in html: String) -> Double? {
        currentSeriesDetailValue(for: keys, in: html).flatMap(numberValue)
    }

    static func currentSeriesDetailCompactCountText(for keys: [String], in html: String) -> String? {
        guard let detail = currentSeriesDetail(in: html),
              let count = intValue(for: keys, in: detail), count >= 0 else {
            return nil
        }

        if count >= 100_000_000 { return compactCount(Double(count) / 100_000_000, unit: "亿") }
        if count >= 10_000 { return compactCount(Double(count) / 10_000, unit: "万") }
        return String(count)
    }

    static func selectedCoverURL(in html: String, baseURL: URL, title: String?) -> String? {
        let candidates = coverCandidates(in: html, baseURL: baseURL)
        return CoverURLSelector.preferred(candidates, title: title)?.url
    }

    static func currentSeriesSocialInfoValue(
        for keys: [String],
        nestedKeys: [String] = [],
        in html: String
    ) -> String? {
        guard let socialInfo = currentSeriesSocialInfo(in: html) else { return nil }
        for nestedKey in nestedKeys {
            guard let nested = value(for: nestedKey, in: socialInfo) as? [String: Any] else { continue }
            if let text = firstScalarText(for: keys, in: nested) { return text }
        }
        return firstScalarText(for: keys, in: socialInfo)
    }

    static func currentSeriesSocialInfoDecimalValue(
        for keys: [String],
        nestedKeys: [String] = [],
        in html: String
    ) -> Double? {
        currentSeriesSocialInfoValue(for: keys, nestedKeys: nestedKeys, in: html).flatMap(numberValue)
    }

    static func currentSeriesSocialInfoIntValue(for keys: [String], in html: String) -> Int? {
        guard let value = currentSeriesSocialInfoValue(for: keys, in: html),
              let number = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return number
    }

    static func officialRating(in html: String) -> Double? {
        currentSeriesSocialInfoDecimalValue(
            for: ["rating", "score", "series_score", "official_score"],
            in: html
        ) ?? currentSeriesDetailDecimalValue(
            for: ["rating", "score", "series_score", "official_score"],
            in: html
        ) ?? decimalValue(for: ["rating", "og:rating"], in: html)
    }

    static func officialHeatText(in html: String) -> String? {
        currentSeriesSocialInfoValue(
            for: ["text", "heat", "hot_text", "hot_value", "play_count", "total_play_count", "view_count"],
            nestedKeys: ["hot_score_data"],
            in: html
        ) ?? currentSeriesDetailValue(
            for: ["heat", "heat_score", "hot_value", "play_count", "total_play_count", "view_count"],
            in: html
        ) ?? currentSeriesDetailCompactCountText(for: ["popularity"], in: html)
            ?? currentSeriesDetailValue(for: ["popularity"], in: html)
            ?? value(for: ["heat", "og:heat"], in: html)
    }

    static func officialHeatText(in html: String, fallbackHTML: String) -> String? {
        officialHeatText(in: html) ?? officialHeatText(in: fallbackHTML)
    }

    static func officialHeatScore(in html: String) -> Double? {
        if let text = currentSeriesSocialInfoValue(
            for: ["text", "heat", "hot_text", "hot_value", "play_count", "total_play_count", "view_count"],
            nestedKeys: ["hot_score_data"],
            in: html
        ), let number = numberValue(text) {
            return number
        }

        if let score = currentSeriesSocialInfoDecimalValue(
            for: ["value", "score", "hot_score", "hot_value"],
            nestedKeys: ["hot_score_data"],
            in: html
        ) {
            return score
        }

        if let detailHeat = currentSeriesDetailValue(
            for: ["heat", "heat_score", "hot_value", "play_count", "total_play_count", "view_count", "popularity"],
            in: html
        ), let number = numberValue(detailHeat) {
            return number
        }

        return value(for: ["heat", "og:heat"], in: html).flatMap(numberValue)
    }

    static func officialHeatScore(in html: String, fallbackHTML: String) -> Double? {
        officialHeatScore(in: html) ?? officialHeatScore(in: fallbackHTML)
    }

    private static func currentSeriesDetail(in html: String) -> [String: Any]? {
        guard let routerData = routerData(in: html),
              let loaderData = routerData["loaderData"] as? [String: Any] else {
            return nil
        }

        if let detailPage = loaderData["detail_page"] as? [String: Any],
           let seriesDetail = detailPage["seriesDetail"] as? [String: Any] {
            return seriesDetail
        }

        if let reminderPage = loaderData["video-remind-share_page"] as? [String: Any],
           let pageData = reminderPage["pageData"] as? [String: Any],
           let seriesDetail = pageData["video_detail_data"] as? [String: Any] {
            return seriesDetail
        }

        return currentVideoAnimationSharePage(in: routerData)?["series_data"] as? [String: Any]
    }

    private static func currentVideoAnimationSharePage(in html: String) -> [String: Any]? {
        guard let routerData = routerData(in: html) else { return nil }
        return currentVideoAnimationSharePage(in: routerData)
    }

    private static func currentVideoAnimationSharePage(in routerData: [String: Any]) -> [String: Any]? {
        guard let loaderData = routerData["loaderData"] as? [String: Any],
              let sharePage = loaderData["video-animation-share_page"] as? [String: Any] else {
            return nil
        }
        return sharePage["pageData"] as? [String: Any]
    }

    fileprivate static func isVideoAnimationSharePage(in html: String) -> Bool {
        currentVideoAnimationSharePage(in: html)?["series_data"] is [String: Any]
    }

    static func isVideoReminderSharePage(in html: String) -> Bool {
        guard let loaderData = routerData(in: html)?["loaderData"] as? [String: Any] else { return false }
        return loaderData["video-remind-share_page"] != nil
    }

    static func reminderRelatedSeriesIDs(in html: String) -> [String] {
        guard let loaderData = routerData(in: html)?["loaderData"] as? [String: Any],
              let reminderPage = loaderData["video-remind-share_page"] as? [String: Any],
              let pageData = reminderPage["pageData"] as? [String: Any],
              let recommendations = pageData["recommend_series"] as? [[String: Any]] else {
            return []
        }
        return recommendations.compactMap { firstScalarText(for: ["series_id"], in: $0) }
            .filter { isOfficialSeriesID($0) }
    }

    private static func currentSeriesSocialInfo(in html: String) -> [String: Any]? {
        guard let routerData = routerData(in: html),
              let loaderData = routerData["loaderData"] as? [String: Any],
              let detailPage = loaderData["detail_page"] as? [String: Any],
              let socialInfo = detailPage["seriesSocialInfo"] as? [String: Any] else {
            return nil
        }
        return socialInfo
    }

    static func completionStatus(in html: String) -> String? {
        let keys = [
            "is_finished", "is_finish", "is_end", "is_complete", "completed",
            "finish_status", "serial_status", "status"
        ]

        if let detail = currentSeriesDetail(in: html) {
            for key in keys {
                if let rawValue = value(for: key, in: detail),
                   let status = normalizedCompletionStatus(rawValue) {
                    return status
                }
            }
        }

        if let text = value(for: ["completion_status", "serial_status", "status"], in: html) {
            return normalizedCompletionStatus(text)
        }
        return nil
    }

    static func onlineDate(in html: String) -> Date? {
        let keys = [
            "online_time", "online_date", "publish_time", "publish_date",
            "release_time", "release_date", "first_online_time", "series_online_time",
            "launch_time", "datePublished", "date_published"
        ]
        let value = currentSeriesDetailValue(for: keys, in: html)
            ?? self.value(for: ["article:published_time", "og:article:published_time", "datePublished"] + keys, in: html)
        guard let value else { return nil }

        if let timestamp = Double(value) {
            let seconds = timestamp > 10_000_000_000 ? timestamp / 1_000 : timestamp
            guard seconds >= 946_684_800, seconds <= Date.now.timeIntervalSince1970 + 31_536_000 else {
                return nil
            }
            return Date(timeIntervalSince1970: seconds)
        }

        let iso8601 = ISO8601DateFormatter()
        if let date = iso8601.date(from: value) { return date }
        iso8601.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso8601.date(from: value) { return date }

        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    static func appointmentDate(in html: String) -> Date? {
        let detailText = currentSeriesDetailValue(
            for: ["series_subtitles", "subtitles", "appointment", "schedule", "release_time"],
            in: html
        ) ?? ""
        let text = [detailText, stripTags(html)].joined(separator: " ")
        let patterns = [
            #"(20\d{2})\s*[年./-]\s*(\d{1,2})\s*[月./-]\s*(\d{1,2})\s*日?"#,
            #"(\d{1,2})\s*[月./-]\s*(\d{1,2})\s*日"#
        ]

        for (patternIndex, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                    in: text,
                    range: NSRange(text.startIndex..<text.endIndex, in: text)
                  ) else { continue }

            let monthIndex = patternIndex == 0 ? 2 : 1
            let dayIndex = patternIndex == 0 ? 3 : 2
            guard let month = Range(match.range(at: monthIndex), in: text).flatMap({ Int(text[$0]) }),
                  let day = Range(match.range(at: dayIndex), in: text).flatMap({ Int(text[$0]) }),
                  (1...12).contains(month), (1...31).contains(day) else { continue }

            let year = patternIndex == 0
                ? Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) }
                : Calendar.current.component(.year, from: .now)
            guard let year, (2000...2200).contains(year) else { continue }

            var components = DateComponents()
            components.calendar = Calendar.current
            components.timeZone = .current
            components.year = year
            components.month = month
            components.day = day
            if let date = components.date,
               date >= Calendar.current.startOfDay(for: .now) {
                return date
            }
        }
        return nil
    }

    static func appointmentIsUnknown(in html: String) -> Bool {
        let detailText = currentSeriesDetailValue(
            for: ["series_subtitles", "subtitles", "appointment", "schedule", "status"],
            in: html
        ) ?? ""
        let text = [detailText, stripTags(html)].joined(separator: " ")
        return text.contains("敬请期待") || text.contains("即将上线") || text.contains("预约")
    }

    private static func normalizedCompletionStatus(_ rawValue: Any) -> String? {
        if let value = rawValue as? Bool {
            return value ? SeriesCompletionStatus.completed.rawValue : SeriesCompletionStatus.ongoing.rawValue
        }
        if let number = rawValue as? NSNumber, !isBooleanNSNumber(number) {
            return number.intValue == 0
                ? SeriesCompletionStatus.ongoing.rawValue
                : SeriesCompletionStatus.completed.rawValue
        }

        guard let text = scalarText(rawValue)?.lowercased() else { return nil }
        if text.contains("完结") || text.contains("已完") || text.contains("finished")
            || text.contains("complete") || text == "end" || text == "ended" {
            return SeriesCompletionStatus.completed.rawValue
        }
        if text.contains("未完") || text.contains("连载") || text.contains("更新")
            || text.contains("ongoing") || text.contains("serial") || text.contains("uncomplete") {
            return SeriesCompletionStatus.ongoing.rawValue
        }
        return nil
    }

    private static func firstScalarText(for keys: [String], in dictionary: [String: Any]) -> String? {
        for key in keys {
            if let rawValue = value(for: key, in: dictionary), let text = scalarText(rawValue) {
                return text
            }
        }
        return nil
    }

    private static func value(for key: String, in dictionary: [String: Any]) -> Any? {
        if let value = dictionary[key] { return value }
        if let match = dictionary.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
            return match.value
        }
        for nestedKey in [
            "info", "data", "metadata", "series_info", "novel", "book", "original", "source",
            "novel_info", "book_info", "original_work", "source_work",
            "novelInfo", "bookInfo", "originalWork", "sourceWork"
        ] {
            guard let nested = dictionary[nestedKey] as? [String: Any] else { continue }
            if let value = value(for: key, in: nested) { return value }
        }
        return nil
    }

    private static func scalarText(_ rawValue: Any) -> String? {
        if let text = rawValue as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = rawValue as? NSNumber, !isBooleanNSNumber(number) {
            return number.stringValue
        }
        if let values = rawValue as? [String] {
            let joined = values.joined(separator: ",")
            return joined.isEmpty ? nil : joined
        }
        if let values = rawValue as? [Any] {
            let texts = values.compactMap { scalarText($0) }
            return texts.isEmpty ? nil : texts.joined(separator: ",")
        }
        if let dictionary = rawValue as? [String: Any] {
            for key in ["value", "text", "name", "score", "count"] {
                if let nested = value(for: key, in: dictionary), let text = scalarText(nested) {
                    return text
                }
            }
        }
        return nil
    }

    static func value(for keys: [String], in html: String) -> String? {
        let metaPattern = #"<meta\b[^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: metaPattern, options: [.caseInsensitive]) else {
            return nil
        }

        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in regex.matches(in: html, range: fullRange) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let lowerTag = tag.lowercased()
            guard keys.contains(where: { key in
                let lowerKey = key.lowercased()
                return lowerTag.contains("name=\"\(lowerKey)\"")
                    || lowerTag.contains("property=\"\(lowerKey)\"")
                    || lowerTag.contains("name='\(lowerKey)'")
                    || lowerTag.contains("property='\(lowerKey)'")
            }) else {
                continue
            }

            if let content = attribute(named: "content", in: tag) {
                return unescape(content)
            }
        }
        return nil
    }

    static func title(in html: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: #"<title\b[^>]*>(.*?)</title>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              let valueRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let value = unescape(String(html[valueRange]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func decimalValue(for keys: [String], in html: String) -> Double? {
        guard let value = value(for: keys, in: html) else {
            return nil
        }
        return numberValue(value)
    }

    private static func numberValue(_ rawValue: String) -> Double? {
        let value = rawValue.replacingOccurrences(of: ",", with: "")
        guard let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..<value.endIndex, in: value)),
              let range = Range(match.range, in: value),
              let number = Double(String(value[range])) else {
            return nil
        }

        if value.contains("亿") { return number * 100_000_000 }
        if value.contains("万") { return number * 10_000 }
        return number
    }

    private static func compactCount(_ value: Double, unit: String) -> String {
        let rounded = value.rounded()
        let number = abs(value - rounded) < 0.000_001
            ? String(format: "%.0f", value)
            : String(format: "%.1f", value)
        return "\(number)\(unit)"
    }

    static func coverCandidates(in html: String, baseURL: URL) -> [CoverImageCandidate] {
        var candidates: [CoverImageCandidate] = []

        guard let metaRegex = try? NSRegularExpression(pattern: #"<meta\b[^>]*>"#, options: [.caseInsensitive]) else {
            return candidates
        }
        let htmlRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in metaRegex.matches(in: html, range: htmlRange) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let lowerTag = tag.lowercased()
            let isImageMeta = [
                "og:image",
                "og:image:url",
                "twitter:image",
                "twitter:image:src"
            ].contains { key in
                lowerTag.contains("property=\"\(key)\"")
                    || lowerTag.contains("name=\"\(key)\"")
                    || lowerTag.contains("property='\(key)'")
                    || lowerTag.contains("name='\(key)'")
            }
            let isCoverMeta = lowerTag.contains("cover")
                || lowerTag.contains("poster")
                || lowerTag.contains("\"image\"")
                || lowerTag.contains("'image'")
            guard isImageMeta || isCoverMeta,
                  let rawValue = attribute(named: "content", in: tag) else { continue }
            append(rawValue, context: tag, baseURL: baseURL, to: &candidates)
        }

        if let linkRegex = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive]) {
            for match in linkRegex.matches(in: html, range: htmlRange) {
                guard let tagRange = Range(match.range, in: html) else { continue }
                let tag = String(html[tagRange])
                let lowerTag = tag.lowercased()
                let isPreloadedImage = lowerTag.contains("rel=\"preload\"")
                    && lowerTag.contains("as=\"image\"")
                guard isPreloadedImage
                    || lowerTag.contains("image_src")
                    || lowerTag.contains("cover")
                    || lowerTag.contains("poster"),
                      let rawValue = attribute(named: "href", in: tag) else { continue }
                append(rawValue, context: tag, baseURL: baseURL, to: &candidates)
            }
        }

        if let imageRegex = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive]) {
            for match in imageRegex.matches(in: html, range: htmlRange) {
                guard let tagRange = Range(match.range, in: html) else { continue }
                let tag = String(html[tagRange])
                for attributeName in ["src", "data-src", "data-original", "data-lazy-src", "data-image"] {
                    if let rawValue = attribute(named: attributeName, in: tag) {
                        append(rawValue, context: tag, baseURL: baseURL, to: &candidates)
                    }
                }
                if let rawValue = attribute(named: "srcset", in: tag) {
                    append(firstSrcsetValue(rawValue), context: tag, baseURL: baseURL, to: &candidates)
                }
            }
        }

        if let jsonLDRegex = try? NSRegularExpression(
            pattern: #"<script\b[^>]*type=[\"']application/ld\+json[\"'][^>]*>(.*?)</script>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) {
            for match in jsonLDRegex.matches(in: html, range: htmlRange) {
                guard let valueRange = Range(match.range(at: 1), in: html) else { continue }
                let json = unescape(String(html[valueRange]))
                appendJSONImages(from: json, baseURL: baseURL, to: &candidates)
            }
        }

        if let jsonImageRegex = try? NSRegularExpression(
            pattern: #"[\"'](?:cover|coverUrl|cover_url|poster|posterUrl|poster_url|image|imageUrl|image_url|thumbnailUrl|thumbnail_url|contentUrl|content_url)[\"']\s*:\s*[\"']([^\"']+)[\"']"#,
            options: [.caseInsensitive]
        ) {
            for match in jsonImageRegex.matches(in: html, range: htmlRange) {
                guard let valueRange = Range(match.range(at: 1), in: html),
                      let matchRange = Range(match.range, in: html) else { continue }
                append(String(html[valueRange]), context: String(html[matchRange]), baseURL: baseURL, to: &candidates)
            }
        }

        let currentCovers = currentSeriesDetailCovers(in: html, baseURL: baseURL)
        let rejectedVideoCoverURLs = Set(
            currentCovers
                .filter { $0.context.lowercased().contains("share-video-cover") }
                .map(\.url)
        )
        if !rejectedVideoCoverURLs.isEmpty {
            candidates = candidates.map { candidate in
                guard rejectedVideoCoverURLs.contains(candidate.url) else { return candidate }
                return CoverImageCandidate(
                    url: candidate.url,
                    context: candidate.context + " share-video-cover"
                )
            }
        }

        candidates.append(contentsOf: currentCovers.map { candidate in
            guard rejectedVideoCoverURLs.contains(candidate.url),
                  !candidate.context.lowercased().contains("share-video-cover") else {
                return candidate
            }
            return CoverImageCandidate(
                url: candidate.url,
                context: candidate.context + " share-video-cover"
            )
        })

        return candidates.filter { !isVideoFrameCandidate($0) }
    }

    // The SSR payload identifies the current work; videoList contains related works.
    static func currentSeriesDetailCover(
        in html: String,
        baseURL: URL
    ) -> CoverImageCandidate? {
        guard currentSeriesDetail(in: html) != nil else { return nil }

        return currentSeriesDetailCovers(in: html, baseURL: baseURL).first
    }

    private static func currentSeriesDetailCovers(
        in html: String,
        baseURL: URL
    ) -> [CoverImageCandidate] {
        guard let seriesDetail = currentSeriesDetail(in: html) else { return [] }

        let coverKeys = [
            "series_cover_fallback", "vertical_cover", "portrait_cover", "poster", "poster_url",
            "series_cover", "small_series_cover", "series_cover_uri", "series_cover_info",
            "cover", "cover_url"
        ]
        let isLandscapeShare = isVideoAnimationSharePage(in: html) && landscapeVideo(in: seriesDetail)
        var candidates: [CoverImageCandidate] = []

        for key in coverKeys {
            guard let rawValue = value(for: key, in: seriesDetail) else { continue }
            for rawCover in imageStrings(from: rawValue) {
                var value = unescape(rawCover)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("//") { value = "https:\(value)" }
                guard let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                    continue
                }

                let seriesName = (seriesDetail["series_name"] as? String) ?? (seriesDetail["title"] as? String) ?? ""
                let videoLikeKey = [
                    "series_cover", "small_series_cover", "series_cover_uri", "series_cover_info"
                ].contains(key.lowercased())
                let videoMarker = isLandscapeShare && videoLikeKey ? " share-video-cover" : ""
                let context = "official-current-series-cover key=\(key)\(videoMarker) seriesDetail series_name=\(seriesName)"
                candidates.append(CoverImageCandidate(url: url.absoluteString, context: context))
            }
        }

        return candidates
    }

    private static func imageStrings(from value: Any) -> [String] {
        if let string = value as? String {
            return [string]
        }
        if let dictionary = value as? [String: Any] {
            return ["url", "uri", "src", "image", "cover"]
                .compactMap { dictionary[$0] as? String }
        }
        if let array = value as? [Any] {
            return array.flatMap { imageStrings(from: $0) }
        }
        return []
    }

    private static func isVideoFrameCandidate(_ candidate: CoverImageCandidate) -> Bool {
        let value = "\(candidate.url) \(candidate.context)".lowercased()
        return [
            "first-frame", "first_frame", "video-frame", "video_frame",
            "snapshot", "screenshot", "video-still", "video_still",
            "share-video-cover", "episode-cover", "episode_cover", "horiz-cover", "horiz_cover",
            "play_url", "play-url"
        ].contains { value.contains($0) }
    }

    private static func landscapeVideo(in seriesDetail: [String: Any]) -> Bool {
        guard let videoMeta = value(for: "video_meta", in: seriesDetail) as? [String: Any],
              let width = intValue(for: ["width"], in: videoMeta),
              let height = intValue(for: ["height"], in: videoMeta) else {
            return false
        }
        return width > height
    }

    private static func routerData(in html: String) -> [String: Any]? {
        guard let markerRange = html.range(of: "_ROUTER_DATA"),
              let objectStart = html[markerRange.upperBound...].firstIndex(of: "{"),
              let objectEnd = endOfJSONObject(in: html, from: objectStart) else {
            return nil
        }

        let json = String(html[objectStart..<objectEnd])
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            return nil
        }
        return dictionary
    }

    private static func endOfJSONObject(in text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var insideString = false
        var escaped = false
        var index = start

        while index < text.endIndex {
            let character = text[index]
            if insideString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    insideString = false
                }
            } else if character == "\"" {
                insideString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    return text.index(after: index)
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func appendJSONImages(
        from json: String,
        baseURL: URL,
        to candidates: inout [CoverImageCandidate]
    ) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return
        }
        appendJSONImages(from: object, context: "json-ld \(json)", baseURL: baseURL, to: &candidates)
    }

    private static func appendJSONImages(
        from value: Any,
        context: String,
        baseURL: URL,
        to candidates: inout [CoverImageCandidate]
    ) {
        if let dictionary = value as? [String: Any] {
            for (key, child) in dictionary {
                let lowerKey = key.lowercased()
                if ["image", "cover", "coverurl", "cover_url", "poster", "posterurl", "poster_url", "thumbnailurl", "thumbnail_url", "contenturl", "content_url"].contains(lowerKey) {
                    if let imageURL = child as? String {
                        append(imageURL, context: context + " \"\(key)\":\"image\"", baseURL: baseURL, to: &candidates)
                    } else if let imageDictionary = child as? [String: Any],
                              let imageURL = imageDictionary["url"] as? String {
                        append(imageURL, context: context + " \"\(key)\":\"image\"", baseURL: baseURL, to: &candidates)
                    }
                }
                appendJSONImages(from: child, context: context, baseURL: baseURL, to: &candidates)
            }
        } else if let array = value as? [Any] {
            for child in array {
                appendJSONImages(from: child, context: context, baseURL: baseURL, to: &candidates)
            }
        }
    }

    private static func append(
        _ rawValue: String,
        context: String,
        baseURL: URL,
        to candidates: inout [CoverImageCandidate]
    ) {
        var value = unescape(rawValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("//") { value = "https:\(value)" }
        guard let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return
        }
        candidates.append(CoverImageCandidate(url: url.absoluteString, context: context))
    }

    private static func firstSrcsetValue(_ value: String) -> String {
        value
            .split(separator: ",", maxSplits: 1)
            .first?
            .split(whereSeparator: \.isWhitespace)
            .first
            .map(String.init) ?? value
    }

    static func seasons(in html: String, baseURL: URL) -> [PublicSeasonMetadata] {
        let currentSeasons = currentSeriesSeason(in: html, baseURL: baseURL).map { [$0] } ?? []
        let structuredSeasons = PublicSeasonMetadataMerger.merge(
            primary: currentSeasons,
            supplement: relatedSeasons(in: html, baseURL: baseURL)
        )
        var unassignedEpisodes: [(number: Int, title: String?, url: String?, sourceVid: String)] = []

        // The SSR payload is authoritative for the current work. Avoid letting
        // unrelated navigation links create phantom seasons or episodes.
        if !structuredSeasons.isEmpty {
            return structuredSeasons
                .map { season in
                    var copy = season
                    copy.episodes.sort { $0.episodeNumber < $1.episodeNumber }
                    return copy
                }
                .sorted { $0.seasonNumber < $1.seasonNumber }
        }

        var seasonsByNumber: [Int: PublicSeasonMetadata] = [:]

        guard let anchorRegex = try? NSRegularExpression(
            pattern: #"<a\b[^>]*>.*?</a>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return []
        }

        let htmlRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in anchorRegex.matches(in: html, range: htmlRange) {
            guard let matchRange = Range(match.range, in: html) else { continue }
            let anchor = String(html[matchRange])
            guard let openingEnd = anchor.firstIndex(of: ">"),
                  let closingStart = anchor.range(of: "</a", options: [.caseInsensitive])?.lowerBound else {
                continue
            }

            let openingTag = String(anchor[...openingEnd])
            let rawText = String(anchor[anchor.index(after: openingEnd)..<closingStart])
            let text = unescape(stripTags(rawText))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let href = attribute(named: "href", in: openingTag)
            let resolvedURL = href.flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL }
            let resolvedString = resolvedURL?.absoluteString
            let seasonNumber = attribute(named: "data-season", in: openingTag).flatMap { Int($0) }
                ?? firstSeasonNumber(in: text)
                ?? resolvedURL.flatMap { queryInt(named: ["season", "s"], in: $0) }
                ?? firstSeasonNumber(in: resolvedString ?? "")
            let episodeNumber = attribute(named: "data-episode", in: openingTag).flatMap { Int($0) }
                ?? firstEpisodeNumber(in: text)
                ?? resolvedURL.flatMap { queryInt(named: ["episode", "ep", "e"], in: $0) }
                ?? firstEpisodeNumber(in: resolvedString ?? "")

            if let seasonNumber, (1...999).contains(seasonNumber) {
                var season = seasonsByNumber[seasonNumber] ?? PublicSeasonMetadata(
                    seasonNumber: seasonNumber,
                    title: "第\(seasonNumber)季",
                    episodeCount: 0,
                    sourceURL: resolvedString,
                    episodes: []
                )
                if season.sourceURL == nil { season.sourceURL = resolvedString }
                if !text.isEmpty, firstEpisodeNumber(in: text) == nil {
                    season.title = TitleNormalizer.normalize(text) ?? season.title
                }
                if let count = episodeCount(in: text) {
                    season.episodeCount = max(season.episodeCount, count)
                }
                if let episodeNumber, (1...99999).contains(episodeNumber) {
                    let episode = PublicEpisodeMetadata(
                        sourceVid: resolvedString ?? "s\(seasonNumber)-e\(episodeNumber)",
                        episodeNumber: episodeNumber,
                        title: episodeTitle(from: text, episodeNumber: episodeNumber),
                        webURL: resolvedString
                    )
                    if !season.episodes.contains(where: { $0.episodeNumber == episodeNumber }) {
                        season.episodes.append(episode)
                    }
                    season.episodeCount = max(season.episodeCount, episodeNumber)
                }
                seasonsByNumber[seasonNumber] = season
            } else if let episodeNumber, (1...99999).contains(episodeNumber) {
                unassignedEpisodes.append((
                    number: episodeNumber,
                    title: episodeTitle(from: text, episodeNumber: episodeNumber),
                    url: resolvedString,
                    sourceVid: resolvedString ?? "e\(episodeNumber)"
                ))
            }
        }

        let globalSeasonCount = firstNumber(in: html, patterns: [
            #"(?:共|total\s*)\s*([0-9]{1,3})\s*(?:季|seasons?)"#
        ])
        if seasonsByNumber.isEmpty, let globalSeasonCount, (1...SeasonDiscoveryLimits.maximumSeasons).contains(globalSeasonCount) {
            for number in 1...globalSeasonCount {
                seasonsByNumber[number] = PublicSeasonMetadata(
                    seasonNumber: number,
                    title: "第\(number)季",
                    episodeCount: 0,
                    sourceURL: nil,
                    episodes: []
                )
            }
        }

        if seasonsByNumber.isEmpty, !unassignedEpisodes.isEmpty {
            seasonsByNumber[1] = PublicSeasonMetadata(
                seasonNumber: 1,
                title: "第1季",
                episodeCount: 0,
                sourceURL: nil,
                episodes: []
            )
        }

        if seasonsByNumber.count == 1, !unassignedEpisodes.isEmpty,
           var season = seasonsByNumber.values.first {
            for item in unassignedEpisodes where !season.episodes.contains(where: { $0.episodeNumber == item.number }) {
                season.episodes.append(PublicEpisodeMetadata(
                    sourceVid: item.sourceVid,
                    episodeNumber: item.number,
                    title: item.title,
                    webURL: item.url
                ))
            }
            season.episodeCount = max(season.episodeCount, season.episodes.map(\.episodeNumber).max() ?? 0)
            seasonsByNumber[season.seasonNumber] = season
        }

        if seasonsByNumber.count == 1, let seasonNumber = seasonsByNumber.keys.first,
           let totalEpisodeCount = firstNumber(in: html, patterns: [
               #"(?:共|total\s*)\s*([0-9]{1,5})\s*(?:集|episodes?)"#
           ]) {
            var season = seasonsByNumber[seasonNumber]!
            season.episodeCount = max(season.episodeCount, totalEpisodeCount)
            seasonsByNumber[seasonNumber] = season
        }

        return seasonsByNumber.values
            .map { season in
                var copy = season
                copy.episodes.sort { $0.episodeNumber < $1.episodeNumber }
                copy.isEpisodeCountEstimated = true
                return copy
            }
            .sorted { $0.seasonNumber < $1.seasonNumber }
    }

    static func officialDetailSeasons(in html: String, baseURL: URL) -> [PublicSeasonMetadata] {
        guard let current = officialSeasonPage(in: html, baseURL: baseURL) else { return [] }
        let related = relatedSeasons(in: html, baseURL: baseURL).filter { season in
            guard let sourceURL = season.sourceURL,
                  let url = URL(string: sourceURL) else { return false }
            return officialSeriesID(in: url) != nil
        }
        return PublicSeasonMetadataMerger.merge(primary: [current.season], supplement: related)
            .map { season in
                var verifiedSeason = season
                verifiedSeason.isOfficialSeason = true
                return verifiedSeason
            }
            .sorted { $0.seasonNumber < $1.seasonNumber }
    }

    private static func currentSeriesSeason(in html: String, baseURL: URL, allowUnknownCount: Bool = false) -> PublicSeasonMetadata? {
        guard let detail = currentSeriesDetail(in: html),
              let name = value(for: "series_name", in: detail).flatMap({ scalarText($0) })
                ?? value(for: "title", in: detail).flatMap({ scalarText($0) }) else {
            return nil
        }

        let seasonNumber = firstSeasonNumber(in: seasonSpelling(name)) ?? 1
        let directCount = intValue(for: ["episode_cnt", "episode_count", "serial_count"], in: detail)
        let nestedCount = nestedIntValue(for: ["episode_cnt"], nestedKeys: ["series_episode_info"], in: detail)
        let plannedTotal = nestedIntValue(for: ["episode_total_cnt"], nestedKeys: ["series_episode_info"], in: detail)
        let episodeCount = [directCount, nestedCount, plannedTotal].compactMap { $0 }.first { $0 > 0 } ?? 0
        let hasPublishedCount = [directCount, nestedCount].contains { ($0 ?? 0) > 0 }
        let sourceURL = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)?.url?.absoluteString
        let routerData = routerData(in: html)
        let sharePage = routerData.flatMap { currentVideoAnimationSharePage(in: $0) }
        let listedVids = value(for: "vid_list", in: detail) as? [Any] ?? []
        let videoData = value(for: "video_data", in: detail) as? [String: Any] ?? [:]
        let indexedEpisodes = (value(for: "video_list", in: videoData) as? [[String: Any]] ?? [])
            .enumerated()
            .compactMap { index, item -> PublicEpisodeMetadata? in
                guard let sourceVid = firstScalarText(for: ["vid", "video_id", "source_vid"], in: item) else {
                    return nil
                }
                let episodeNumber = intValue(for: ["vid_index", "episode_number", "episode_num"], in: item)
                    ?? index + 1
                guard episodeNumber > 0 else { return nil }
                return PublicEpisodeMetadata(
                    sourceVid: sourceVid,
                    episodeNumber: episodeNumber,
                    title: firstScalarText(for: ["title", "video_name", "name"], in: item),
                    webURL: firstScalarText(for: ["web_url", "url", "share_url"], in: item)
                )
            }
            .sorted { $0.episodeNumber < $1.episodeNumber }
        let rawIDs = listedVids.isEmpty
            ? (sharePage.flatMap { value(for: "chapter_ids", in: $0) as? [Any] } ?? [])
            : listedVids
        let listedEpisodes = rawIDs.compactMap { scalarText($0) }.enumerated().map { index, sourceVid in
            PublicEpisodeMetadata(sourceVid: sourceVid, episodeNumber: index + 1, title: nil, webURL: nil)
        }
        let episodes = indexedEpisodes.isEmpty ? listedEpisodes : indexedEpisodes

        let observedCount = episodes.map(\.episodeNumber).max() ?? 0
        guard allowUnknownCount || episodeCount > 0 || observedCount > 0 else { return nil }
        return PublicSeasonMetadata(
            seasonNumber: seasonNumber,
            title: "第\(seasonNumber)季",
            episodeCount: episodeCount > 0 ? episodeCount : observedCount,
            sourceURL: sourceURL,
            episodes: episodes,
            isEpisodeCountEstimated: !hasPublishedCount
        )
    }

    private static func relatedSeasons(in html: String, baseURL: URL) -> [PublicSeasonMetadata] {
        guard let routerData = routerData(in: html),
              let loaderData = routerData["loaderData"] as? [String: Any],
              let detailPage = loaderData["detail_page"] as? [String: Any],
              let currentDetail = detailPage["seriesDetail"] as? [String: Any],
              let currentName = firstScalarText(for: ["series_name", "title", "name"], in: currentDetail) else {
            return []
        }

        let nestedVideoData = value(for: "video_data", in: detailPage) as? [String: Any]
        let videoList = detailPage["videoList"] as? [[String: Any]]
            ?? detailPage["video_list"] as? [[String: Any]]
            ?? nestedVideoData?["video_list"] as? [[String: Any]]
            ?? []
        guard let currentBase = TitleNormalizer.seriesKey(seasonBaseName(currentName)) else { return [] }
        return videoList.compactMap { item in
            guard let name = firstScalarText(for: ["series_name", "title", "name"], in: item),
                  TitleNormalizer.seriesKey(seasonBaseName(name)) == currentBase,
                  let seasonNumber = firstSeasonNumber(in: name),
                  let seriesID = firstScalarText(for: ["series_id", "book_id", "id"], in: item) else {
                return nil
            }

            let episodeCount = intValue(for: ["episode_cnt", "episode_count", "serial_count"], in: item)
                ?? nestedIntValue(for: ["episode_cnt", "episode_total_cnt"], nestedKeys: ["series_episode_info"], in: item)
                ?? firstScalarText(for: ["episode_right_text"], in: item).flatMap { Self.episodeCount(in: $0) }
                ?? 0
            let vidValues = (value(for: "vid_list", in: item) as? [Any] ?? [])
                .compactMap { scalarText($0) }
            let episodes = vidValues.enumerated().map { index, sourceVid in
                PublicEpisodeMetadata(sourceVid: sourceVid, episodeNumber: index + 1, title: nil, webURL: nil)
            }
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)
            components?.queryItems = [URLQueryItem(name: "series_id", value: seriesID)]
            return PublicSeasonMetadata(
                seasonNumber: seasonNumber,
                title: TitleNormalizer.normalize(name) ?? "第\(seasonNumber)季",
                episodeCount: max(episodeCount, episodes.count),
                sourceURL: components?.url?.absoluteString,
                episodes: episodes,
                isEpisodeCountEstimated: episodeCount <= 0
            )
        }
    }

    static func relatedDramaSeasonCandidates(in html: String) -> [String: Int] {
        let inline = (routerData(in: html)?["loaderData"] as? [String: Any])?["detail_page"] as? [String: Any]
        let streamed = streamedPageData(in: html, routeName: "detail_page", field: "recommendations")
        let payloads = [streamed, inline?["recommendations"] as? [String: Any], inline].compactMap { $0 }
        var candidates: [String: Int] = [:]
        for payload in payloads {
            for key in ["relatedDramas", "videoList", "video_list"] {
                for item in payload[key] as? [[String: Any]] ?? [] {
                    guard let id = firstScalarText(for: ["series_id"], in: item), isOfficialSeriesID(id) else { continue }
                    let title = firstScalarText(for: ["series_name", "series_title", "title"], in: item)
                    let seasonNumber = title.flatMap(explicitSeasonNumber(in:)) ?? 0
                    if candidates[id, default: 0] == 0 { candidates[id] = seasonNumber }
                }
            }
        }
        return candidates
    }

    private static func seasonBaseName(_ value: String) -> String {
        value
            .replacingOccurrences(of: #"第\s*[0-9一二三四五六七八九十百零〇两]+\s*季"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\bseason\s*[0-9]+\b"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func attribute(named name: String, in tag: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*([\\\"'])(.*?)\\1"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        guard let match = regex.firstMatch(in: tag, range: range),
              let valueRange = Range(match.range(at: 2), in: tag) else {
            return nil
        }
        return String(tag[valueRange])
    }

    private static func stripTags(_ value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<[^>]+>"#) else {
            return value
        }
        return regex.stringByReplacingMatches(
            in: value,
            range: NSRange(value.startIndex..<value.endIndex, in: value),
            withTemplate: " "
        )
    }

    private static func firstSeasonNumber(in value: String) -> Int? {
        if let number = firstNumber(in: value, patterns: [
            #"(?:第\s*)?([0-9]{1,3})\s*季"#,
            #"\bseason\s*([0-9]{1,3})\b"#,
            #"\bs([0-9]{1,3})\b"#
        ]) {
            return number
        }
        return TitleNormalizer.seasonNumber(value)
    }

    private static func firstEpisodeNumber(in value: String) -> Int? {
        firstNumber(in: value, patterns: [
            #"(?:第\s*)?([0-9]{1,5})\s*集"#,
            #"\bepisode\s*([0-9]{1,5})\b"#,
            #"\bep\.?\s*([0-9]{1,5})\b"#
        ])
    }

    private static func episodeCount(in value: String) -> Int? {
        firstNumber(in: value, patterns: [
            #"(?:共|total\s*)\s*([0-9]{1,5})\s*(?:集|episodes?)"#
        ])
    }

    private static func firstNumber(in value: String, patterns: [String]) -> Int? {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: value, range: range),
                  let numberRange = Range(match.range(at: 1), in: value),
                  let number = Int(String(value[numberRange])) else {
                continue
            }
            return number
        }
        return nil
    }

    private static func intValue(for keys: [String], in dictionary: [String: Any]) -> Int? {
        for key in keys {
            guard let rawValue = value(for: key, in: dictionary) else { continue }
            if let number = rawValue as? NSNumber, !isBooleanNSNumber(number) {
                return number.intValue
            }
            if let text = scalarText(rawValue), let number = Int(text) {
                return number
            }
        }
        return nil
    }

    private static func isBooleanNSNumber(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func nestedIntValue(
        for keys: [String],
        nestedKeys: [String],
        in dictionary: [String: Any]
    ) -> Int? {
        for nestedKey in nestedKeys {
            guard let nested = value(for: nestedKey, in: dictionary) as? [String: Any] else { continue }
            if let number = intValue(for: keys, in: nested) { return number }
        }
        return nil
    }

    private static func queryInt(named names: [String], in url: URL) -> Int? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems else {
            return nil
        }
        for name in names {
            if let value = items.first(where: { $0.name.lowercased() == name })?.value,
               let number = Int(value) {
                return number
            }
        }
        return nil
    }

    private static func episodeTitle(from text: String, episodeNumber: Int) -> String? {
        let value = text
            .replacingOccurrences(of: "第\(episodeNumber)集", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_|丨·:：")))
        return value.isEmpty ? nil : value
    }

    private static func unescape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
