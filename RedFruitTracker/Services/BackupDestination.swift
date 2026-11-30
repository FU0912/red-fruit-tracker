import Foundation

enum BackupDestination: Sendable {
    case manual
    case automatic

    static let pathLabel = "iCloud 云盘 → 漫剧记录 → iCloud Drive"
    static let authorizationKey = "redFruitTracker.fixedBackupFolderBookmark"
    private static let path = ["漫剧记录", "iCloud Drive"]
    private static let cloudDocsRoot = "com~apple~CloudDocs"
    private var filenamePrefix: String { self == .manual ? "漫剧记录备份" : "漫剧记录自动备份" }

    static var isConfigured: Bool { UserDefaults.standard.data(forKey: authorizationKey) != nil }

    static func reusableBookmark() -> Data? {
        let defaults = UserDefaults.standard
        let legacySettings = ["redFruitTracker.backupDestination.manual", "redFruitTracker.backupDestination.automatic"]
        let bookmarks = legacySettings.compactMap { defaults.dictionary(forKey: $0)?["folderBookmark"] as? Data }
            + [defaults.data(forKey: "redFruitTracker.automaticFileBackupFolderBookmark")].compactMap { $0 }

        return bookmarks.first { bookmark in
            (try? withFolder(bookmark: bookmark) { _ in true }) == true
        }
    }

    static func makeBookmark(for selection: URL) throws -> Data {
        guard selection.startAccessingSecurityScopedResource() else { throw DestinationError.accessDenied }
        let bookmark: Data
        do {
            defer { selection.stopAccessingSecurityScopedResource() }
            _ = try targetFolder(in: selection)
            bookmark = try selection.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        try withFolder(bookmark: bookmark) { _ in }
        return bookmark
    }

    func write(_ archive: LibraryBackupArchive, calendar: Calendar = .autoupdatingCurrent) throws {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.authorizationKey) else {
            throw DestinationError.notConfigured
        }
        let data = try archive.encodedData()
        try Self.withFolder(bookmark: bookmark) { folder in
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
            case .notConfigured: return "请先在备份菜单点「授权固定备份目录」。"
            case .wrongDirectory: return "请选择「\(BackupDestination.pathLabel)」或它的上一级「漫剧记录」。"
            case .permissionExpired: return "备份目录授权已失效，请重新授权。"
            case .accessDenied: return "iOS 未授予这个备份目录的访问权限，请重新授权。"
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
