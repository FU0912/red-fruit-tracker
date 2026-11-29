import Foundation

enum BackupDestination: String, Identifiable, Sendable {
    case manual
    case automatic

    var id: Self { self }
    var title: String { self == .manual ? "手动备份设置" : "自动备份设置" }
    private var filenamePrefix: String { self == .manual ? "漫剧记录备份" : "漫剧记录自动备份" }
    private var settingsKey: String { "redFruitTracker.backupDestination.\(rawValue)" }
    private static let legacyFolderKey = "redFruitTracker.automaticFileBackupFolderBookmark"
    private static let legacyNameKey = "redFruitTracker.automaticFileBackupFolderName"

    private var settings: [String: Any]? { UserDefaults.standard.dictionary(forKey: settingsKey) }
    private var legacyFolderBookmark: Data? {
        guard self == .automatic, settings == nil else { return nil }
        return UserDefaults.standard.data(forKey: Self.legacyFolderKey)
    }

    private var folderBookmark: Data? { settings?["folderBookmark"] as? Data ?? legacyFolderBookmark }
    var isConfigured: Bool { folderBookmark != nil }

    var locationName: String? {
        guard isConfigured else { return nil }
        if let name = settings?["name"] as? String { return name }
        guard let bookmark = legacyFolderBookmark else { return nil }
        return UserDefaults.standard.string(forKey: Self.legacyNameKey)
            ?? (try? Self.resolve(bookmark))?.lastPathComponent
            ?? "原自动备份文件夹"
    }

    func saveFolder(_ folder: URL) throws {
        let bookmark: Data
        do {
            let hasAccess = folder.startAccessingSecurityScopedResource()
            defer { if hasAccess { folder.stopAccessingSecurityScopedResource() } }
            guard hasAccess || Self.isInAppDocuments(folder) else { throw DestinationError.accessDenied }
            bookmark = try folder.bookmarkData(
                options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil
            )
        }

        let resolvedFolder = try Self.resolve(bookmark)
        let hasAccess = resolvedFolder.startAccessingSecurityScopedResource()
        defer { if hasAccess { resolvedFolder.stopAccessingSecurityScopedResource() } }
        guard hasAccess || Self.isInAppDocuments(resolvedFolder) else { throw DestinationError.accessDenied }
        guard try resolvedFolder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw DestinationError.notDirectory
        }

        let name = [folder.deletingLastPathComponent().lastPathComponent, folder.lastPathComponent]
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
        UserDefaults.standard.set(["name": name, "folderBookmark": bookmark], forKey: settingsKey)
    }

    func write(_ archive: LibraryBackupArchive, calendar: Calendar = .autoupdatingCurrent) throws {
        guard let folderBookmark else { throw DestinationError.notConfigured }
        try writeSnapshot(archive, to: folderBookmark, calendar: calendar)
    }

    private func writeSnapshot(_ archive: LibraryBackupArchive, to bookmark: Data, calendar: Calendar) throws {
        let data = try archive.encodedData()
        let folder = try Self.resolve(bookmark)
        let hasAccess = folder.startAccessingSecurityScopedResource()
        defer { if hasAccess { folder.stopAccessingSecurityScopedResource() } }
        guard hasAccess || Self.isInAppDocuments(folder) else { throw DestinationError.accessDenied }
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw DestinationError.notDirectory
        }

        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordinationError) { directory in
            let file = snapshotURL(in: directory, date: archive.exportedAt, calendar: calendar)
            result = Result { try data.write(to: file, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }

    private static func isInAppDocuments(_ folder: URL) -> Bool {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        let root = documents.resolvingSymlinksInPath().standardizedFileURL.path
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.path
        return path == root || path.hasPrefix(root + "/")
    }

    private static func resolve(_ bookmark: Data) throws -> URL {
        var isStale = false
        let folder = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
        guard !isStale else { throw DestinationError.permissionExpired }
        return folder
    }

    private enum DestinationError: LocalizedError {
        case notConfigured
        case notDirectory
        case permissionExpired
        case accessDenied

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "请先设置备份位置。"
            case .notDirectory: return "请选择一个文件夹。"
            case .permissionExpired: return "备份位置的授权已失效，请重新设置。"
            case .accessDenied: return "iOS 未授予这个备份目录的访问权限。"
            }
        }
    }

    private func snapshotURL(in folder: URL, date: Date, calendar: Calendar) -> URL {
        let stem = "\(filenamePrefix)_\(Self.timestamp(date, calendar: calendar))"
        let file = folder.appendingPathComponent("\(stem).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return file }
        return folder.appendingPathComponent("\(stem)_\(UUID().uuidString.prefix(8)).json")
    }

    static func timestamp(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy.MM.dd__HH.mm"
        return formatter.string(from: date)
    }
}
