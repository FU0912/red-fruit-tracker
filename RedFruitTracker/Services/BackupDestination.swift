import Foundation

enum BackupDestination: String, Identifiable, Sendable {
    case manual
    case automatic

    var id: Self { self }
    var title: String { self == .manual ? "手动备份设置" : "自动备份设置" }
    var suggestedFolderName: String { self == .manual ? "Manual Backups" : "Automatic Backups" }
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
    private var fileBookmark: Data? { settings?["fileBookmark"] as? Data }
    var isConfigured: Bool { folderBookmark != nil || fileBookmark != nil }

    var locationName: String? {
        guard isConfigured else { return nil }
        if let name = settings?["name"] as? String { return name }
        guard let bookmark = legacyFolderBookmark else { return nil }
        return UserDefaults.standard.string(forKey: Self.legacyNameKey)
            ?? (try? Self.resolve(bookmark))?.lastPathComponent
            ?? "原自动备份文件夹"
    }

    struct SavedFile: Sendable {
        let name: String
        fileprivate let bookmark: Data
    }

    struct ExportFile: Identifiable, Sendable {
        let url: URL
        let date: Date
        var id: URL { url }

        func discard() {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    func prepareBackupForSaving(_ archive: LibraryBackupArchive) throws -> ExportFile {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let data = try archive.encodedData()
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            let file = snapshotURL(in: staging, date: archive.exportedAt, calendar: .autoupdatingCurrent)
            try data.write(to: file, options: .atomic)
            return ExportFile(url: file, date: archive.exportedAt)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    func captureSavedFile(_ file: URL) throws -> SavedFile {
        let hasAccess = file.startAccessingSecurityScopedResource()
        defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
        guard hasAccess || Self.isInAppDocuments(file) else { throw DestinationError.accessDenied }
        let bookmark = try file.bookmarkData(
            options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil
        )
        let name = "\(file.deletingLastPathComponent().lastPathComponent) / \(file.lastPathComponent)"
        return SavedFile(name: name, bookmark: bookmark)
    }

    func confirmSavedFile(_ selection: SavedFile) throws {
        let file = try Self.resolve(selection.bookmark)
        let hasAccess = file.startAccessingSecurityScopedResource()
        defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
        guard hasAccess || Self.isInAppDocuments(file) else { throw DestinationError.accessDenied }
        let other = self == .manual ? Self.automatic : Self.manual
        if let bookmark = other.fileBookmark,
           let otherFile = try? Self.resolve(bookmark),
           otherFile.standardizedFileURL == file.standardizedFileURL {
            throw DestinationError.sharedFile
        }
        try Self.withWritableFile(file) { handle in
            let data = try handle.readToEnd() ?? Data()
            guard (try? LibraryBackupArchive.decode(data)) != nil else {
                throw DestinationError.invalidBackup
            }
        }
        UserDefaults.standard.set(["name": selection.name, "fileBookmark": selection.bookmark], forKey: settingsKey)
    }

    private static func isInAppDocuments(_ file: URL) -> Bool {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        return file.resolvingSymlinksInPath().standardizedFileURL.path
            .hasPrefix(documents.resolvingSymlinksInPath().standardizedFileURL.path + "/")
    }

    func write(_ archive: LibraryBackupArchive, calendar: Calendar = .autoupdatingCurrent) throws {
        if let fileBookmark {
            let data = try archive.encodedData()
            let target = try Self.resolve(fileBookmark)
            try Self.withWritableFile(target) { handle in
                let previousData = try handle.readToEnd() ?? Data()
                do {
                    try Self.replaceContents(of: handle, with: data)
                } catch {
                    try? Self.replaceContents(of: handle, with: previousData)
                    throw error
                }
            }
        } else if let folderBookmark {
            try writeSnapshot(archive, to: folderBookmark, calendar: calendar)
        } else {
            throw DestinationError.notConfigured
        }
    }

    private func writeSnapshot(_ archive: LibraryBackupArchive, to bookmark: Data, calendar: Calendar) throws {
        let data = try archive.encodedData()
        let folder = try Self.resolve(bookmark)
        let hasAccess = folder.startAccessingSecurityScopedResource()
        defer { if hasAccess { folder.stopAccessingSecurityScopedResource() } }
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

    private static func withWritableFile(_ file: URL, perform: (FileHandle) throws -> Void) throws {
        let hasAccess = file.startAccessingSecurityScopedResource()
        defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: &coordinationError) { url in
            result = Result {
                let handle = try FileHandle(forUpdating: url)
                defer { try? handle.close() }
                try perform(handle)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }

    private static func replaceContents(of handle: FileHandle, with data: Data) throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: data)
        try handle.truncate(atOffset: UInt64(data.count))
        try handle.synchronize()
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
        case sharedFile
        case invalidBackup

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "请先设置备份位置。"
            case .notDirectory: return "请选择一个文件夹。"
            case .permissionExpired: return "备份位置的授权已失效，请重新设置。"
            case .accessDenied: return "iOS 未授予这份备份文件的访问权限。"
            case .sharedFile: return "这份文件已用于另一种备份，请另存一份。"
            case .invalidBackup: return "请选择漫剧记录导出的有效备份 JSON 文件。"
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
