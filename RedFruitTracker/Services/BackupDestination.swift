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

    func selectFolder(_ folder: URL, firstBackup archive: LibraryBackupArchive) throws {
        let bookmark = try Self.makeBookmark(for: folder)
        // Verify the saved grant is sufficient before switching the configured destination.
        try writeSnapshot(archive, to: bookmark, calendar: .autoupdatingCurrent)
        UserDefaults.standard.set(["name": folder.lastPathComponent, "folderBookmark": bookmark], forKey: settingsKey)
    }

    func prepareSave(_ archive: LibraryBackupArchive, in stagingFolder: URL) throws -> URL {
        let data = try archive.encodedData()
        try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
        let file = stagingFolder.appendingPathComponent("\(filenamePrefix)_最新.json")
        try data.write(to: file, options: .atomic)
        return file
    }

    func selectSavedFile(_ file: URL) throws {
        let bookmark = try Self.makeBookmark(for: file)
        let target = try Self.resolve(bookmark)
        let other = self == .manual ? Self.automatic : Self.manual
        if let otherBookmark = other.fileBookmark,
           let otherFile = try? Self.resolve(otherBookmark),
           target.standardizedFileURL.path == otherFile.standardizedFileURL.path {
            throw DestinationError.sharedFile
        }
        try Self.withWritableFile(target) { _ in }
        let name = "\(file.deletingLastPathComponent().lastPathComponent) / \(file.lastPathComponent)"
        UserDefaults.standard.set(["name": name, "fileBookmark": bookmark], forKey: settingsKey)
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

        let file = snapshotURL(in: folder, date: archive.exportedAt, calendar: calendar)
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: &coordinationError) { url in
            result = Result { try data.write(to: url, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }

    private static func makeBookmark(for url: URL) throws -> Data {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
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
        case sharedFile

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "请先设置备份位置。"
            case .notDirectory: return "请选择一个文件夹。"
            case .permissionExpired: return "备份位置的授权已失效，请重新设置。"
            case .sharedFile: return "这个备份文件已被另一种备份使用，请选择其他保存位置。"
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
