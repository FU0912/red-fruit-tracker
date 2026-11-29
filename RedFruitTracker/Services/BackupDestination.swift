import Foundation

enum BackupDestination: String, Identifiable, Sendable {
    case manual
    case automatic

    var id: Self { self }
    var title: String { self == .manual ? "导出备份设置" : "自动备份设置" }
    private var filenamePrefix: String { self == .manual ? "漫剧记录备份" : "漫剧记录自动备份" }
    private var settingsKey: String { "redFruitTracker.backupDestination.\(rawValue)" }
    private static let legacyFolderKey = "redFruitTracker.automaticFileBackupFolderBookmark"
    private static let legacyNameKey = "redFruitTracker.automaticFileBackupFolderName"

    private var settings: [String: Any]? { UserDefaults.standard.dictionary(forKey: settingsKey) }
    var isConfigured: Bool { locationName != nil }

    var locationName: String? {
        if let name = settings?["name"] as? String { return name }
        if self == .manual { return "在我的 iPhone / 漫剧记录 / 备份" }
        guard let bookmark = UserDefaults.standard.data(forKey: Self.legacyFolderKey) else { return nil }
        return UserDefaults.standard.string(forKey: Self.legacyNameKey)
            ?? (try? Self.resolve(bookmark))?.lastPathComponent
            ?? "原自动备份文件夹"
    }

    func selectLocalFolder() {
        UserDefaults.standard.set(["name": "在我的 iPhone / 漫剧记录 / 备份"], forKey: settingsKey)
    }

    func selectSavedFile(_ url: URL) throws {
        let bookmark = try Self.makeBookmark(for: url)
        let savedURL = try Self.resolve(bookmark)
        let confirmedAccess = savedURL.startAccessingSecurityScopedResource()
        defer { if confirmedAccess { savedURL.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var accessResult: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: savedURL, options: [], error: &coordinationError) { scopedFile in
            accessResult = Result {
                let file = try FileHandle(forUpdating: scopedFile)
                try file.close()
            }
        }
        if let coordinationError { throw coordinationError }
        guard let accessResult else { throw CocoaError(.fileWriteUnknown) }
        try accessResult.get()

        let name = "\(url.deletingLastPathComponent().lastPathComponent) / \(url.lastPathComponent)"
        UserDefaults.standard.set(["name": name, "bookmark": bookmark], forKey: settingsKey)
    }

    func write(_ archive: LibraryBackupArchive, calendar: Calendar = .autoupdatingCurrent, locally: Bool = false) throws {
        let data = try archive.encodedData()
        let folder = URL.documentsDirectory.appendingPathComponent("备份", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(
            to: snapshotURL(in: folder, date: archive.exportedAt, calendar: calendar),
            options: .atomic
        )
        guard !locally else { return }

        if let bookmark = settings?["bookmark"] as? Data {
            try updateExternalBackup(bookmark, data: data, date: archive.exportedAt, calendar: calendar, isFolder: false)
        } else if self == .automatic, settings == nil,
                  let bookmark = UserDefaults.standard.data(forKey: Self.legacyFolderKey) {
            try updateExternalBackup(bookmark, data: data, date: archive.exportedAt, calendar: calendar, isFolder: true)
        }
    }

    func prepareExport(_ archive: LibraryBackupArchive) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let data = try archive.encodedData()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(filenamePrefix)_最新.json")
        try data.write(to: file, options: .atomic)
        return file
    }

    private static func resolve(_ bookmark: Data) throws -> URL {
        var isStale = false
        return try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
    }

    private static func makeBookmark(for url: URL) throws -> Data {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func updateExternalBackup(
        _ bookmark: Data, data: Data, date: Date, calendar: Calendar, isFolder: Bool
    ) throws {
        let target = try Self.resolve(bookmark)
        let hasAccess = target.startAccessingSecurityScopedResource()
        defer { if hasAccess { target.stopAccessingSecurityScopedResource() } }

        let file = isFolder ? snapshotURL(in: target, date: date, calendar: calendar) : target
        var coordinationError: NSError?
        var writeResult: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: isFolder ? [] : .forReplacing, error: &coordinationError) { url in
            writeResult = Result {
                do {
                    try data.write(to: url, options: .atomic)
                } catch let error as CocoaError where !isFolder && error.code == .fileWriteNoPermission {
                    // A file-only grant can allow editing the file but deny creating a sibling.
                    let handle = try FileHandle(forUpdating: url)
                    defer { try? handle.close() }
                    let previousData = try handle.readToEnd() ?? Data()
                    do {
                        try Self.replaceContents(of: handle, with: data)
                    } catch {
                        try? Self.replaceContents(of: handle, with: previousData)
                        throw error
                    }
                }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let writeResult else { throw CocoaError(.fileWriteUnknown) }
        try writeResult.get()
    }

    private static func replaceContents(of handle: FileHandle, with data: Data) throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: data)
        try handle.truncate(atOffset: UInt64(data.count))
        try handle.synchronize()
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
        formatter.dateFormat = "yyyy.MM.dd__HH.mm"
        return formatter.string(from: date)
    }
}
