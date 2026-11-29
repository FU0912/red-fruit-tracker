import Foundation

enum BackupDestination: String, CaseIterable, Identifiable, Sendable {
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

    struct FolderSelection: Equatable, Sendable {
        let rootName: String
        let bookmark: Data
        let components: [String]

        var name: String { ([rootName] + components).joined(separator: " / ") }

        init(folder: URL, holdsAccess: Bool) throws {
            guard holdsAccess || BackupDestination.isInAppDocuments(folder) else {
                throw DestinationError.accessDenied
            }

            bookmark = try folder.bookmarkData(
                options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil
            )
            rootName = folder.lastPathComponent
            components = []
        }

        fileprivate init(rootName: String, bookmark: Data, components: [String] = []) {
            self.rootName = rootName
            self.bookmark = bookmark
            self.components = components
        }

        var parent: Self? {
            guard !components.isEmpty else { return nil }
            return Self(rootName: rootName, bookmark: bookmark, components: Array(components.dropLast()))
        }

        func child(named name: String) -> Self {
            Self(rootName: rootName, bookmark: bookmark, components: components + [name])
        }

        func subfolders() throws -> [String] {
            try withFolder { folder in
                var error: NSError?
                var result: Result<[String], Error>?
                NSFileCoordinator().coordinate(readingItemAt: folder, options: [.withoutChanges], error: &error) { directory in
                    result = Result {
                        try FileManager.default.contentsOfDirectory(
                            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                            options: [.skipsHiddenFiles, .skipsPackageDescendants]
                        )
                        .filter {
                            let properties = try $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                            return properties.isDirectory == true && properties.isSymbolicLink != true
                        }
                        .map(\.lastPathComponent)
                        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                    }
                }
                if let error { throw error }
                guard let result else { throw CocoaError(.fileReadUnknown) }
                return try result.get()
            }
        }

        fileprivate func withFolder<Value>(_ operation: (URL) throws -> Value) throws -> Value {
            let root = try BackupDestination.resolve(bookmark)
            let hasAccess = root.startAccessingSecurityScopedResource()
            defer { if hasAccess { root.stopAccessingSecurityScopedResource() } }
            guard hasAccess || BackupDestination.isInAppDocuments(root) else {
                throw DestinationError.accessDenied
            }

            var folder = root
            for name in components {
                guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
                    throw DestinationError.notDirectory
                }
                folder.appendPathComponent(name, isDirectory: true)
                let properties = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard properties.isDirectory == true, properties.isSymbolicLink != true else {
                    throw DestinationError.notDirectory
                }
            }
            return try operation(folder)
        }
    }

    var savedFolder: FolderSelection? {
        guard let folderBookmark else { return nil }
        return FolderSelection(
            rootName: settings?["rootName"] as? String ?? locationName ?? "备份文件夹",
            bookmark: folderBookmark,
            components: settings?["components"] as? [String] ?? []
        )
    }

    func saveFolder(_ selection: FolderSelection) {
        UserDefaults.standard.set(
            [
                "name": selection.name,
                "rootName": selection.rootName,
                "folderBookmark": selection.bookmark,
                "components": selection.components
            ],
            forKey: settingsKey
        )
    }

    func write(_ archive: LibraryBackupArchive, calendar: Calendar = .autoupdatingCurrent) throws {
        guard let savedFolder else { throw DestinationError.notConfigured }
        let data = try archive.encodedData()
        try savedFolder.withFolder { folder in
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
