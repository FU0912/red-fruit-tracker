import Foundation
import Security
import SwiftData
import SwiftUI

enum ServerSyncKeychain {
    static let service = "com.f.redfruittracker.server-sync"
    static let account = "api-key"

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            attributes.forEach { item[$0.key] = $0.value }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw ServerSyncError.keychainWriteFailed
            }
        } else if status != errSecSuccess {
            throw ServerSyncError.keychainWriteFailed
        }
    }
}

enum ServerSyncError: LocalizedError {
    case invalidURL
    case missingAPIKey
    case invalidResponse
    case server(status: Int, message: String)
    case keychainWriteFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "服务器地址无效，请填写 https:// 开头的地址。"
        case .missingAPIKey:
            return "尚未填写服务器 API 密钥。"
        case .invalidResponse:
            return "服务器返回的数据格式无效。"
        case .server(let status, let message):
            return "服务器请求失败（\(status)）：\(message)"
        case .keychainWriteFailed:
            return "API 密钥保存失败。"
        }
    }
}

struct ServerHealthResponse: Decodable, Sendable {
    let ok: Bool
    let service: String
    let version: String
}

struct ServerSyncUploadResponse: Decodable, Sendable {
    let revision: Int
    let updatedAt: String
}

struct ServerSyncDownloadResponse: Decodable, Sendable {
    let snapshot: ServerSyncSnapshot?
    let updatedAt: String?
    let revision: Int?
    let unchanged: Bool?
}

struct ServerSyncTrashItem: Decodable, Identifiable, Sendable {
    let id: String
    let sourceSeriesID: String
    let deletedAt: String
    let expiresAt: String
}

struct ServerSyncTrashListResponse: Decodable, Sendable {
    let items: [ServerSyncTrashItem]
}

struct ServerSyncTrashResponse: Decodable, Sendable {
    let trashID: String
    let revision: Int
    let updatedAt: String
    let expiresAt: String
}

struct ServerSeriesSyncRecord: Codable, Equatable, Sendable {
    let sourceSeriesID: String
    let title: String
    let sourceURL: String?
    let coverURL: String?
    let onlineDate: Date?
    let intro: String
    let tagsText: String
    let officialRating: Double?
    let officialRatingCount: Int?
    let officialHeatScore: Double?
    let officialHeatText: String?
    let completionStatus: String?
    let isSerializing: Bool?
    let manualSeasonCount: Int?
    let relatedIPKey: String?
    let originalTitle: String?
    let originalCoverURL: String?
    let originalURL: String?
    let originalRating: Double?
    let originalStatus: String?
    let createdAt: Date
    let updatedAt: Date

    init(_ value: SeriesBackupRecord) {
        sourceSeriesID = value.sourceSeriesID
        title = value.title
        sourceURL = value.sourceURL
        coverURL = value.coverURL
        onlineDate = value.onlineDate
        intro = value.intro
        tagsText = value.tagsText
        officialRating = value.officialRating
        officialRatingCount = value.officialRatingCount
        officialHeatScore = value.officialHeatScore
        officialHeatText = value.officialHeatText
        completionStatus = value.completionStatus
        isSerializing = value.isSerializing
        manualSeasonCount = value.manualSeasonCount
        relatedIPKey = value.relatedIPKey
        originalTitle = value.originalTitle
        originalCoverURL = value.originalCoverURL
        originalURL = value.originalURL
        originalRating = value.originalRating
        originalStatus = value.originalStatus
        createdAt = value.createdAt
        updatedAt = value.updatedAt
    }
}

struct ServerSeasonSyncRecord: Codable, Equatable, Sendable {
    let sourceSeasonKey: String
    let sourceSeriesID: String
    let seasonNumber: Int
    let title: String
    let episodeCount: Int
    let isUnverifiedSeason: Bool?
    let isManualSeason: Bool?
    let sourceURL: String?
    let myRating: Double?
    let review: String
    let updatedAt: Date

    init(_ value: SeasonBackupRecord) {
        sourceSeasonKey = value.sourceSeasonKey
        sourceSeriesID = value.sourceSeriesID
        seasonNumber = value.seasonNumber
        title = value.title
        episodeCount = value.episodeCount
        isUnverifiedSeason = value.isUnverifiedSeason
        isManualSeason = value.isManualSeason
        sourceURL = value.sourceURL
        myRating = value.myRating
        review = value.review
        updatedAt = value.updatedAt
    }
}

struct ServerEpisodeSyncRecord: Codable, Equatable, Sendable {
    let sourceVid: String
    let sourceSeriesID: String
    let seasonNumber: Int
    let episodeNumber: Int
    let title: String
    let webURL: String?
    let isWatched: Bool
    let watchedAt: Date?

    init(_ value: EpisodeBackupRecord) {
        sourceVid = value.sourceVid
        sourceSeriesID = value.sourceSeriesID
        seasonNumber = value.seasonNumber
        episodeNumber = value.episodeNumber
        title = value.title
        webURL = value.webURL
        isWatched = value.isWatched
        watchedAt = value.watchedAt
    }
}

struct ServerPersonalSyncRecord: Codable, Equatable, Sendable {
    let sourceSeriesID: String
    let currentSeasonNumber: Int?
    let currentEpisodeNumber: Int?
    let myRating: Double?
    let characterRatingsJSON: String?
    let review: String
    let localShelfState: String
    let followsUpdates: Bool
    let followedAt: Date?
    let viewingStatusChangedAt: Date?
    let nextSeasonDate: Date?
    let nextSeasonDateUnknown: Bool?
    let updatedAt: Date

    init(_ value: PersonalBackupRecord) {
        sourceSeriesID = value.sourceSeriesID
        currentSeasonNumber = value.currentSeasonNumber
        currentEpisodeNumber = value.currentEpisodeNumber
        myRating = value.myRating
        characterRatingsJSON = value.characterRatingsJSON
        review = value.review
        localShelfState = value.localShelfState
        followsUpdates = value.followsUpdates
        followedAt = value.followedAt
        viewingStatusChangedAt = value.viewingStatusChangedAt
        nextSeasonDate = value.nextSeasonDate
        nextSeasonDateUnknown = value.nextSeasonDateUnknown
        updatedAt = value.updatedAt
    }
}

struct ServerOfficialSnapshotSyncRecord: Codable, Equatable, Sendable {
    let sourceSeriesID: String
    let capturedAt: Date
    let officialRating: Double?
    let officialRatingCount: Int?
    let officialHeatScore: Double?
    let officialHeatText: String?
    let likeCount: Int?
    let favoriteCount: Int?
    let reviewCount: Int?
    let seasonCount: Int?
    let episodeCount: Int?
    let seasonCountComparisonData: Data?
    let isSeasonChangeHidden: Bool?

    init(_ value: OfficialSnapshotBackupRecord) {
        sourceSeriesID = value.sourceSeriesID
        capturedAt = value.capturedAt
        officialRating = value.officialRating
        officialRatingCount = value.officialRatingCount
        officialHeatScore = value.officialHeatScore
        officialHeatText = value.officialHeatText
        likeCount = value.likeCount
        favoriteCount = value.favoriteCount
        reviewCount = value.reviewCount
        seasonCount = value.seasonCount
        episodeCount = value.episodeCount
        seasonCountComparisonData = value.seasonCountComparisonData
        isSeasonChangeHidden = value.isSeasonChangeHidden
    }
}

struct ServerImportInboxSyncRecord: Codable, Equatable, Sendable {
    let originalURL: String
    let importedAt: Date
    let status: String
    let failureMessage: String?

    init(_ value: ImportInboxBackupRecord) {
        originalURL = value.originalURL
        importedAt = value.importedAt
        status = value.status
        failureMessage = value.failureMessage
    }
}

struct ServerUpdateNotificationSyncRecord: Codable, Equatable, Sendable {
    let id: String
    let sourceSeriesID: String
    let title: String
    let scheduledAt: Date
    let isRead: Bool
    let isDateUnknown: Bool?
    let createdAt: Date

    init(_ value: UpdateNotificationBackupRecord) {
        id = value.id
        sourceSeriesID = value.sourceSeriesID
        title = value.title
        scheduledAt = value.scheduledAt
        isRead = value.isRead
        isDateUnknown = value.isDateUnknown
        createdAt = value.createdAt
    }
}

struct ServerSyncSnapshot: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let exportedAt: Date
    let series: [ServerSeriesSyncRecord]
    let seasons: [ServerSeasonSyncRecord]
    let episodes: [ServerEpisodeSyncRecord]
    let personalRecords: [ServerPersonalSyncRecord]
    let officialSnapshots: [ServerOfficialSnapshotSyncRecord]
    let importInboxItems: [ServerImportInboxSyncRecord]
    let updateNotifications: [ServerUpdateNotificationSyncRecord]

    init(
        schemaVersion: Int = LibraryBackupArchive.currentSchemaVersion,
        exportedAt: Date = .now,
        series: [ServerSeriesSyncRecord],
        seasons: [ServerSeasonSyncRecord],
        episodes: [ServerEpisodeSyncRecord],
        personalRecords: [ServerPersonalSyncRecord],
        officialSnapshots: [ServerOfficialSnapshotSyncRecord],
        importInboxItems: [ServerImportInboxSyncRecord],
        updateNotifications: [ServerUpdateNotificationSyncRecord]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.series = series
        self.seasons = seasons
        self.episodes = episodes
        self.personalRecords = personalRecords
        self.officialSnapshots = officialSnapshots
        self.importInboxItems = importInboxItems
        self.updateNotifications = updateNotifications
    }

    init(archive: LibraryBackupArchive) {
        schemaVersion = LibraryBackupArchive.currentSchemaVersion
        exportedAt = archive.exportedAt
        series = archive.series.map(ServerSeriesSyncRecord.init)
        seasons = archive.seasons.map(ServerSeasonSyncRecord.init)
        episodes = archive.episodes.map(ServerEpisodeSyncRecord.init)
        personalRecords = archive.personalRecords.map(ServerPersonalSyncRecord.init)
        officialSnapshots = archive.officialSnapshots.map(ServerOfficialSnapshotSyncRecord.init)
        importInboxItems = archive.importInboxItems.map(ServerImportInboxSyncRecord.init)
        updateNotifications = archive.updateNotifications.map(ServerUpdateNotificationSyncRecord.init)
    }
}

@ModelActor
actor ServerSyncSnapshotActor {
    func export(exportedAt: Date = .now) throws -> ServerSyncSnapshot {
        let archive = try LibraryBackupArchive.export(from: modelContext, exportedAt: exportedAt)
        return ServerSyncSnapshot(archive: archive)
    }
}

struct ServerSyncClient: Sendable {
    let baseURL: URL
    let apiKey: String

    init(serverURL: String, apiKey: String) throws {
        let normalized = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(), scheme == "https",
              url.host != nil else {
            throw ServerSyncError.invalidURL
        }
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ServerSyncError.missingAPIKey
        }
        baseURL = url
        self.apiKey = apiKey
    }

    func testConnection() async throws -> ServerHealthResponse {
        try await send(path: "health", method: "GET", body: Optional<Data>.none)
    }

    func upload(_ snapshot: ServerSyncSnapshot) async throws -> ServerSyncUploadResponse {
        let body = try encoded(snapshot)
        return try await send(path: "api/v1/sync/snapshot", method: "PUT", body: body)
    }

    func download(protocolVersion: Int = 1, sinceRevision: Int? = nil) async throws -> ServerSyncDownloadResponse {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("api/v1/sync/snapshot"),
            resolvingAgainstBaseURL: false
        )
        if protocolVersion > 1 || sinceRevision != nil {
            var query = [URLQueryItem(name: "protocol", value: String(protocolVersion))]
            if let sinceRevision {
                query.append(URLQueryItem(name: "sinceRevision", value: String(sinceRevision)))
            }
            components?.queryItems = query
        }
        guard let url = components?.url else { throw ServerSyncError.invalidURL }
        return try await send(url: url, method: "GET", body: Optional<Data>.none)
    }

    func patch(_ changes: ServerSyncSnapshot, baseRevision: Int) async throws -> ServerSyncUploadResponse {
        struct Request: Encodable {
            let baseRevision: Int
            let changes: ServerSyncSnapshot
        }
        let body = try encoded(Request(baseRevision: baseRevision, changes: changes))
        return try await send(path: "api/v1/sync/snapshot", method: "PATCH", body: body)
    }

    func trashSeries(_ sourceSeriesID: String, baseRevision: Int) async throws -> ServerSyncTrashResponse {
        struct Request: Encodable {
            let action: String
            let baseRevision: Int
            let sourceSeriesID: String
        }
        let body = try encoded(Request(action: "trashSeries", baseRevision: baseRevision, sourceSeriesID: sourceSeriesID))
        return try await send(path: "api/v1/sync/snapshot", method: "POST", body: body)
    }

    func listTrash() async throws -> ServerSyncTrashListResponse {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("api/v1/sync/snapshot"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "trash", value: "1")]
        guard let url = components?.url else { throw ServerSyncError.invalidURL }
        return try await send(url: url, method: "GET", body: Optional<Data>.none)
    }

    func restoreTrash(_ trashID: String) async throws -> ServerSyncUploadResponse {
        struct Request: Encodable {
            let action: String
            let trashID: String
        }
        let body = try encoded(Request(action: "restoreTrash", trashID: trashID))
        return try await send(path: "api/v1/sync/snapshot", method: "POST", body: body)
    }

    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private func send<T: Decodable>(
        path: String,
        method: String,
        body: Data?
    ) async throws -> T {
        try await send(url: baseURL.appendingPathComponent(path), method: method, body: body)
    }

    private func send<T: Decodable>(
        url: URL,
        method: String,
        body: Data?
    ) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ServerSyncError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "未知错误"
            throw ServerSyncError.server(status: httpResponse.statusCode, message: message)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ServerSyncError.invalidResponse
        }
    }
}

@MainActor
final class ServerSyncViewModel: ObservableObject {
    static let defaultServerURL = "https://sync.manjilu.xyz"
    private static let serverURLKey = "redFruitTracker.serverSyncURL"

    @Published var serverURLText: String
    @Published var apiKeyText: String = ""
    @Published var statusMessage = "尚未连接服务器"
    @Published var isBusy = false
    @Published var lastServerUpdate: String?
    @Published var trashItems: [ServerSyncTrashItem] = []

    init() {
        let storedURL = UserDefaults.standard.string(forKey: Self.serverURLKey)
        if storedURL?.contains("sslip.io") == true {
            serverURLText = Self.defaultServerURL
            UserDefaults.standard.set(Self.defaultServerURL, forKey: Self.serverURLKey)
        } else {
            serverURLText = storedURL ?? Self.defaultServerURL
        }
        apiKeyText = ServerSyncKeychain.read() ?? ""
    }

    func saveSettings() {
        do {
            UserDefaults.standard.set(serverURLText.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.serverURLKey)
            try ServerSyncKeychain.write(apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines))
            statusMessage = "服务器设置已保存"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func testConnection() {
        run("正在测试服务器连接…") {
            let client = try self.client()
            let response = try await client.testConnection()
            self.statusMessage = "连接成功：\(response.service) \(response.version)"
        }
    }

    func upload(context: ModelContext) {
        run("正在整理本地记录…") {
            let client = try self.client()
            try ServerSyncKeychain.write(self.apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines))
            let actor = ServerSyncSnapshotActor(modelContainer: context.container)
            let snapshot = try await actor.export()
            let response = try await client.upload(snapshot)
            self.lastServerUpdate = response.updatedAt
            self.statusMessage = "已上传 \(snapshot.series.count) 部作品"
        }
    }

    func download(context: ModelContext) {
        run("正在读取服务器记录…") {
            let client = try self.client()
            try ServerSyncKeychain.write(self.apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines))
            let response = try await client.download()
            guard let snapshot = response.snapshot else {
                self.statusMessage = "服务器还没有同步快照"
                return
            }
            try snapshot.apply(to: context)
            self.lastServerUpdate = response.updatedAt
            self.statusMessage = "已拉取 \(snapshot.series.count) 部作品"
        }
    }

    func refreshTrash() {
        run("正在读取服务器回收站…") {
            let response = try await self.client().listTrash()
            self.trashItems = response.items
            self.statusMessage = response.items.isEmpty
                ? "服务器回收站为空"
                : "回收站有 \(response.items.count) 项"
        }
    }

    func restoreTrash(_ item: ServerSyncTrashItem, context: ModelContext) {
        run("正在恢复作品…") {
            try await AutomaticServerSyncCoordinator.shared.restoreTrash(item.id, context: context)
            self.trashItems.removeAll { $0.id == item.id }
            self.statusMessage = "作品已恢复"
        }
    }

    private func client() throws -> ServerSyncClient {
        try ServerSyncClient(serverURL: serverURLText, apiKey: apiKeyText)
    }

    private func run(_ initialMessage: String, operation: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        statusMessage = initialMessage
        Task { @MainActor in
            defer { isBusy = false }
            do {
                try await operation()
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}

struct ServerSyncView: View {
    @Environment(\.modelContext) private var modelContext
    @StateObject private var viewModel = ServerSyncViewModel()

    var body: some View {
        Form {
            Section("服务器") {
                TextField("服务器地址", text: $viewModel.serverURLText)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                SecureField("API 密钥", text: $viewModel.apiKeyText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存设置", action: viewModel.saveSettings)
                Button("测试连接", action: viewModel.testConnection)
                    .disabled(viewModel.isBusy)
            }

            Section("同步") {
                Button {
                    viewModel.upload(context: modelContext)
                } label: {
                    Label("上传本地记录", systemImage: "arrow.up.circle")
                }
                .disabled(viewModel.isBusy)

                Button {
                    viewModel.download(context: modelContext)
                } label: {
                    Label("拉取服务器记录", systemImage: "arrow.down.circle")
                }
                .disabled(viewModel.isBusy)

                if viewModel.isBusy {
                    ProgressView()
                }
                Text(viewModel.statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("数据范围") {
                Text("同步作品、季、集、个人评分、评价、角色、预约和季集变化记录。原图、视频、实况图及其他附件继续保留在本机，不会在此阶段压缩或转码。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("服务器回收站") {
                Button {
                    viewModel.refreshTrash()
                } label: {
                    Label("刷新回收站", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isBusy)

                if viewModel.trashItems.isEmpty {
                    Text("没有可恢复的作品")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.trashItems) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.sourceSeriesID)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text("保留至 \(item.expiresAt)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("恢复") {
                                viewModel.restoreTrash(item, context: modelContext)
                            }
                            .disabled(viewModel.isBusy)
                        }
                    }
                }
            }
        }
        .navigationTitle("服务器同步")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            viewModel.refreshTrash()
        }
    }
}

@MainActor
extension ServerSyncSnapshot {
    func apply(to context: ModelContext) throws {
        var existingSeries = Dictionary(
            uniqueKeysWithValues: try context.fetch(FetchDescriptor<SeriesRecord>()).map { ($0.sourceSeriesID, $0) }
        )
        for value in series {
            let record = existingSeries[value.sourceSeriesID] ?? SeriesRecord(
                sourceSeriesID: value.sourceSeriesID,
                title: value.title,
                sourceURL: value.sourceURL,
                coverURL: value.coverURL,
                onlineDate: value.onlineDate,
                intro: value.intro,
                tagsText: value.tagsText,
                officialRating: value.officialRating,
                officialRatingCount: value.officialRatingCount,
                officialHeatScore: value.officialHeatScore,
                officialHeatText: value.officialHeatText,
                completionStatus: value.completionStatus,
                isSerializing: value.isSerializing == true,
                manualSeasonCount: value.manualSeasonCount,
                relatedIPKey: value.relatedIPKey,
                originalTitle: value.originalTitle,
                originalCoverURL: value.originalCoverURL,
                originalURL: value.originalURL,
                originalRating: value.originalRating,
                originalStatus: value.originalStatus,
                createdAt: value.createdAt,
                updatedAt: value.updatedAt
            )
            record.title = value.title
            record.sourceURL = value.sourceURL
            record.coverURL = value.coverURL
            record.onlineDate = value.onlineDate
            record.intro = value.intro
            record.tagsText = value.tagsText
            record.officialRating = value.officialRating
            record.officialRatingCount = value.officialRatingCount
            record.officialHeatScore = value.officialHeatScore
            record.officialHeatText = value.officialHeatText
            record.completionStatus = value.completionStatus
            record.isSerializing = value.isSerializing == true
            record.manualSeasonCount = value.manualSeasonCount
            record.relatedIPKey = value.relatedIPKey
            record.originalTitle = value.originalTitle
            record.originalCoverURL = value.originalCoverURL
            record.originalURL = value.originalURL
            record.originalRating = value.originalRating
            record.originalStatus = value.originalStatus
            record.createdAt = value.createdAt
            record.updatedAt = value.updatedAt
            if existingSeries[value.sourceSeriesID] == nil {
                context.insert(record)
                existingSeries[value.sourceSeriesID] = record
            }
        }

        var existingSeasons = Dictionary(
            uniqueKeysWithValues: try context.fetch(FetchDescriptor<SeasonRecord>()).map { ($0.sourceSeasonKey, $0) }
        )
        for value in seasons {
            let record = existingSeasons[value.sourceSeasonKey] ?? SeasonRecord(
                sourceSeriesID: value.sourceSeriesID,
                seasonNumber: value.seasonNumber,
                title: value.title,
                episodeCount: value.episodeCount,
                sourceURL: value.sourceURL,
                myRating: value.myRating,
                review: value.review
            )
            record.sourceSeriesID = value.sourceSeriesID
            record.seasonNumber = value.seasonNumber
            record.title = value.title
            record.episodeCount = value.episodeCount
            record.isUnverifiedSeason = value.isUnverifiedSeason
            record.isManualSeason = value.isManualSeason
            record.sourceURL = value.sourceURL
            record.myRating = value.myRating
            record.review = value.review
            record.updatedAt = value.updatedAt
            if existingSeasons[value.sourceSeasonKey] == nil {
                context.insert(record)
                existingSeasons[value.sourceSeasonKey] = record
            }
        }

        var existingEpisodes = Dictionary(
            uniqueKeysWithValues: try context.fetch(FetchDescriptor<EpisodeRecord>()).map { ($0.sourceVid, $0) }
        )
        for value in episodes {
            let record = existingEpisodes[value.sourceVid] ?? EpisodeRecord(
                sourceVid: value.sourceVid,
                sourceSeriesID: value.sourceSeriesID,
                seasonNumber: value.seasonNumber,
                episodeNumber: value.episodeNumber,
                title: value.title,
                webURL: value.webURL,
                isWatched: value.isWatched,
                watchedAt: value.watchedAt
            )
            record.sourceSeriesID = value.sourceSeriesID
            record.seasonNumber = value.seasonNumber
            record.episodeNumber = value.episodeNumber
            record.title = value.title
            record.webURL = value.webURL
            record.isWatched = value.isWatched
            record.watchedAt = value.watchedAt
            if existingEpisodes[value.sourceVid] == nil {
                context.insert(record)
                existingEpisodes[value.sourceVid] = record
            }
        }

        var existingPersonal = Dictionary(
            uniqueKeysWithValues: try context.fetch(FetchDescriptor<PersonalRecord>()).map { ($0.sourceSeriesID, $0) }
        )
        for value in personalRecords {
            let record = existingPersonal[value.sourceSeriesID] ?? PersonalRecord(sourceSeriesID: value.sourceSeriesID)
            record.currentSeasonNumber = value.currentSeasonNumber
            record.currentEpisodeNumber = value.currentEpisodeNumber
            record.myRating = value.myRating
            record.characterRatingsJSON = value.characterRatingsJSON
            record.review = value.review
            record.localShelfState = value.localShelfState
            record.followsUpdates = value.followsUpdates
            record.followedAt = value.followedAt
            record.viewingStatusChangedAt = value.viewingStatusChangedAt
            record.nextSeasonDate = value.nextSeasonDate
            record.nextSeasonDateUnknown = value.nextSeasonDateUnknown
            record.updatedAt = value.updatedAt
            if existingPersonal[value.sourceSeriesID] == nil {
                context.insert(record)
                existingPersonal[value.sourceSeriesID] = record
            }
        }

        let existingSnapshots = try context.fetch(FetchDescriptor<OfficialSnapshot>())
        for value in officialSnapshots {
            let record = existingSnapshots.first {
                $0.sourceSeriesID == value.sourceSeriesID && $0.capturedAt == value.capturedAt
            } ?? OfficialSnapshot(sourceSeriesID: value.sourceSeriesID, capturedAt: value.capturedAt)
            record.officialRating = value.officialRating
            record.officialRatingCount = value.officialRatingCount
            record.officialHeatScore = value.officialHeatScore
            record.officialHeatText = value.officialHeatText
            record.likeCount = value.likeCount
            record.favoriteCount = value.favoriteCount
            record.reviewCount = value.reviewCount
            record.seasonCount = value.seasonCount
            record.episodeCount = value.episodeCount
            record.seasonCountComparisonData = value.seasonCountComparisonData
            record.isSeasonChangeHidden = value.isSeasonChangeHidden
            if !existingSnapshots.contains(where: { $0 === record }) {
                context.insert(record)
            }
        }

        var existingInbox = Dictionary(
            uniqueKeysWithValues: try context.fetch(FetchDescriptor<ImportInboxItem>()).map { ($0.originalURL, $0) }
        )
        for value in importInboxItems {
            let record = existingInbox[value.originalURL] ?? ImportInboxItem(originalURL: value.originalURL)
            record.importedAt = value.importedAt
            record.status = value.status
            record.failureMessage = value.failureMessage
            if existingInbox[value.originalURL] == nil {
                context.insert(record)
                existingInbox[value.originalURL] = record
            }
        }

        var existingNotifications = try context.fetch(FetchDescriptor<UpdateNotificationRecord>())
        for value in updateNotifications {
            let record = existingNotifications.first(where: { $0.id == value.id })
                ?? UpdateNotificationRecord(
                    sourceSeriesID: value.sourceSeriesID,
                    title: value.title,
                    scheduledAt: value.scheduledAt,
                    isRead: value.isRead,
                    createdAt: value.createdAt,
                    isDateUnknown: value.isDateUnknown ?? false
                )
            record.id = value.id
            record.sourceSeriesID = value.sourceSeriesID
            record.title = value.title
            record.scheduledAt = value.scheduledAt
            record.isRead = value.isRead
            record.isDateUnknown = value.isDateUnknown
            record.createdAt = value.createdAt
            if !existingNotifications.contains(where: { $0 === record }) {
                context.insert(record)
                existingNotifications.append(record)
            }
        }

        try context.saveAndNotifyCloudBackup()
    }
}
