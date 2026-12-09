import Foundation

enum BackupDestination: Sendable {
    case automatic

    static let pathLabel = "iCloud 云盘 → 漫剧记录 → iCloud Drive"
    static let mediaFolderName = "漫剧记录媒体库"
    static let authorizationKey = "redFruitTracker.fixedBackupFolderBookmark"
    private static let path = ["漫剧记录", "iCloud Drive"]
    private static let cloudDocsRoot = "com~apple~CloudDocs"
    private var filenamePrefix: String { "漫剧记录自动备份" }

    static var isConfigured: Bool { UserDefaults.standard.data(forKey: authorizationKey) != nil }

    static func reusableBookmark() -> Data? {
        let defaults = UserDefaults.standard
        let legacySettings = ["redFruitTracker.backupDestination.automatic"]
        let bookmarks = legacySettings.compactMap { defaults.dictionary(forKey: $0)?["folderBookmark"] as? Data }
            + [defaults.data(forKey: "redFruitTracker.automaticFileBackupFolderBookmark")].compactMap { $0 }

        return bookmarks.first { bookmark in
            (try? withFolder(bookmark: bookmark) { _ in true }) == true
        }
    }

    func write(_ archive: LibraryBackupArchive, calendar: Calendar = .autoupdatingCurrent) throws {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.authorizationKey) else {
            throw DestinationError.notConfigured
        }
        let parts = try PortableBackupArchive.sidecarParts(from: archive)
        try Self.withFolder(bookmark: bookmark) { folder in
            let mediaFolder = folder.appendingPathComponent(Self.mediaFolderName, isDirectory: true)
            try FileManager.default.createDirectory(at: mediaFolder, withIntermediateDirectories: true)
            for (key, data) in parts.media {
                let mediaURL = mediaFolder.appendingPathComponent(key, isDirectory: false)
                if !FileManager.default.fileExists(atPath: mediaURL.path) {
                    try data.write(to: mediaURL, options: .atomic)
                }
            }
            let file = snapshotURL(in: folder, date: archive.exportedAt, calendar: calendar)
            try PortableBackupArchive.encodedManifestData(from: archive).write(to: file, options: .atomic)
        }
    }

    private static func withFolder<Value>(bookmark: Data, _ operation: (URL) throws -> Value) throws -> Value {
        var isStale = false
        let selection = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &isStale)
        guard !isStale else { throw DestinationError.permissionExpired }
        guard selection.startAccessingSecurityScopedResource() else { throw DestinationError.accessDenied }
        defer { selection.stopAccessingSecurityScopedResource() }
        return try operation(targetFolder(in: selection))
    }

    private static func targetFolder(in selection: URL) throws -> URL {
        let properties = try selection.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else {
            throw DestinationError.wrongDirectory
        }

        let components = selection.standardizedFileURL.pathComponents
        let selectedDepth: Int
        if let rootIndex = components.firstIndex(of: cloudDocsRoot) {
            let relativePath = components.suffix(from: rootIndex + 1)
            guard path.starts(with: relativePath) else { throw DestinationError.wrongDirectory }
            selectedDepth = relativePath.count
        } else if properties.isUbiquitousItem == true, components.suffix(2).elementsEqual(path) {
            selectedDepth = 2
        } else if properties.isUbiquitousItem == true, selection.lastPathComponent == path[0] {
            selectedDepth = 1
        } else {
            throw DestinationError.wrongDirectory
        }

        var folder = selection
        for component in path.dropFirst(selectedDepth) {
            folder.appendPathComponent(component, isDirectory: true)
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw DestinationError.wrongDirectory }
        }
        return folder
    }

    private enum DestinationError: LocalizedError {
        case notConfigured
        case wrongDirectory
        case permissionExpired
        case accessDenied

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "自动备份目录尚未授权。"
            case .wrongDirectory: return "自动备份授权目录不是预期的 iCloud Drive 位置。"
            case .permissionExpired: return "自动备份目录授权已失效。"
            case .accessDenied: return "iOS 未授予自动备份目录访问权限。"
            }
        }
    }

    private func snapshotURL(in folder: URL, date: Date, calendar: Calendar) -> URL {
        let stem = "\(filenamePrefix)_\(Self.timestamp(date, calendar: calendar))"
        let file = folder.appendingPathComponent("\(stem).rftbackup")
        guard FileManager.default.fileExists(atPath: file.path) else { return file }
        return folder.appendingPathComponent("\(stem)_\(UUID().uuidString.prefix(8)).rftbackup")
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
