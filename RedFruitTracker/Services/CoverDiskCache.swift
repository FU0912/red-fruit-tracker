import CryptoKit
import Foundation
import ImageIO

enum CoverDiskCache {
    private static let directory: URL? = {
        guard var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("CoverImageCache", isDirectory: true) else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = false
            try? folder.setResourceValues(values)
            return folder
        } catch {
            return nil
        }
    }()

    static func data(for url: String) -> Data? {
        guard let file = cacheURL(for: url) else { return nil }
        return try? Data(contentsOf: file, options: .mappedIfSafe)
    }

    static func save(_ data: Data, for url: String) {
        guard let file = cacheURL(for: url) else { return }
        try? data.write(to: file, options: .atomic)
    }

    static func restore(_ assets: [String: Data], for coverURLs: Set<String>) {
        for (url, data) in assets where coverURLs.contains(url) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { continue }
            save(data, for: url)
        }
    }

    static func key(for url: String?) -> String? {
        guard let url = url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return nil }
        return url
    }

    private static func cacheURL(for url: String) -> URL? {
        guard let directory else { return nil }
        let digest = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest).appendingPathExtension("image")
    }
}
