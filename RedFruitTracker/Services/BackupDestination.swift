import Foundation

enum BackupDestination: String, Sendable {
    case manual
    case automatic

    private var filenamePrefix: String { self == .manual ? "漫剧记录备份" : "漫剧记录自动备份" }
    private var settingsKey: String { "redFruitTracker.backupDestination.\(rawValue)" }
    private static let legacyFolderKey = "redFruitTracker.automaticFileBackupFolderBookmark"

    private var settings: [String: Any]? { UserDefaults.standard.dictionary(forKey: settingsKey) }
    private var legacyFolderBookmark: Data? {
        guard self == .automatic, settings == nil else { return nil }
        return UserDefaults.standard.data(forKey: Self.legacyFolderKey)
    }

    private var folderBookmark: Data? { settings?["folderBookmark"] as? Data ?? legacyFolderBookmark }
    var isConfigured: Bool { folderBookmark != nil }

    struct ManualExport: Identifiable, Sendable {
        let url: URL
        let date: Date

        var id: URL { url }

        func discard() {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    static func prepareManualExport(_ archive: LibraryBackupArchive) throws -> ManualExport {
        let data = try archive.encodedData()
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let file = Self.manual.snapshotURL(in: staging, date: archive.exportedAt, calendar: .autoupdatingCurrent)
        let export = ManualExport(url: file, date: archive.exportedAt)
        do {
            try data.write(to: file, options: .atomic)
            return export
        } catch {
            export.discard()
            throw error
        }
    }

    func write(_ archive: LibraryBackupArchive, calendar: Calendar = .autoupdatingCurrent) throws {
        guard let folderBookmark else { throw DestinationError.notConfigured }
        let data = try archive.encodedData()
        try withFolder(bookmark: folderBookmark) { folder in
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
    }

    private func withFolder<Value>(bookmark: Data, _ operation: (URL) throws -> Value) throws -> Value {
        let root = try Self.resolve(bookmark)
        let hasAccess = root.startAccessingSecurityScopedResource()
        defer { if hasAccess { root.stopAccessingSecurityScopedResource() } }
        guard hasAccess || Self.isInAppDocuments(root) else {
            throw DestinationError.accessDenied
        }

        var folder = root
        let components = settings?["components"] as? [String] ?? []
        for component in components {
            guard !component.isEmpty, component != ".", component != "..", !component.contains("/") else {
                throw DestinationError.notDirectory
            }
            folder.appendPathComponent(component, isDirectory: true)
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw DestinationError.notDirectory
            }
        }
        return try operation(folder)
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
            case .permissionExpired: return "已保存的自动备份目录授权已失效。"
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
