import CryptoKit
import Foundation
import UniformTypeIdentifiers

extension UTType {
    static let redFruitPortableBackup = UTType(
        exportedAs: "com.f.redfruittracker.portable-backup",
        conformingTo: .data
    )
}

enum PortableBackupArchive {
    struct Decoded: Sendable {
        let archive: LibraryBackupArchive
    }

    struct SidecarParts: Sendable {
        let manifest: Data
        let media: [String: Data]
    }

    private static let magic = Data("RFT_PORTABLE_BACKUP_V1\n".utf8)

    static func encodedData(from archive: LibraryBackupArchive) throws -> Data {
        let parts = try sidecarParts(from: archive)
        return packedData(manifest: parts.manifest, media: parts.media)
    }

    static func encodedManifestData(from archive: LibraryBackupArchive) throws -> Data {
        let parts = try sidecarParts(from: archive)
        return packedData(manifest: parts.manifest, media: [:])
    }

    static func sidecarParts(from archive: LibraryBackupArchive) throws -> SidecarParts {
        var object = try jsonObject(from: archive.encodedData())
        var media: [String: Data] = [:]

        if let coverImages = object["coverImages"] as? [String: Any] {
            var references: [String: String] = [:]
            for (url, value) in coverImages {
                guard let encoded = value as? String,
                      let data = Data(base64Encoded: encoded) else { continue }
                let key = mediaKey(for: data)
                media[key] = data
                references[url] = marker(for: key)
            }
            object["coverImages"] = references.isEmpty ? nil : references
        }

        if var series = object["series"] as? [[String: Any]] {
            for index in series.indices {
                guard let encoded = series[index]["relatedScreenshotData"] as? String,
                      let data = Data(base64Encoded: encoded) else { continue }
                let key = mediaKey(for: data)
                media[key] = data
                series[index]["relatedScreenshotData"] = marker(for: key)
            }
            object["series"] = series
        }

        let manifest = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return SidecarParts(manifest: manifest, media: media)
    }

    private static func packedData(manifest: Data, media: [String: Data]) -> Data {
        var result = magic
        result.reserveCapacity(magic.count + 12 + manifest.count + media.reduce(0) {
            $0 + 10 + $1.key.utf8.count + $1.value.count
        })
        append(UInt64(manifest.count), to: &result)
        result.append(manifest)
        append(UInt32(media.count), to: &result)
        for (key, data) in media.sorted(by: { $0.key < $1.key }) {
            let name = Data(key.utf8)
            append(UInt16(name.count), to: &result)
            result.append(name)
            append(UInt64(data.count), to: &result)
            result.append(data)
        }
        return result
    }

    static func decode(_ data: Data, externalMediaDirectory: URL? = nil) throws -> Decoded {
        var offset = 0
        guard data.starts(with: magic) else { throw Error.invalidContainer }
        offset = magic.count

        let manifestLength = try checkedLength(try readUInt64(from: data, offset: &offset))
        let manifestData = try readData(length: manifestLength, from: data, offset: &offset)
        var object = try jsonObject(from: manifestData)

        let mediaCount = Int(try readUInt32(from: data, offset: &offset))
        var media: [String: Data] = [:]
        for _ in 0..<mediaCount {
            let nameLength = Int(try readUInt16(from: data, offset: &offset))
            let nameData = try readData(length: nameLength, from: data, offset: &offset)
            guard let name = String(data: nameData, encoding: .utf8) else {
                throw Error.invalidContainer
            }
            let fileLength = try checkedLength(try readUInt64(from: data, offset: &offset))
            let fileData = try readData(length: fileLength, from: data, offset: &offset)
            guard mediaKey(for: fileData) == name else { throw Error.invalidContainer }
            media[name] = fileData
        }

        if let externalMediaDirectory,
           let references = object["coverImages"] as? [String: Any] {
            for rawValue in references.values {
                guard let marker = rawValue as? String, let key = key(fromMarker: marker), media[key] == nil else { continue }
                media[key] = try externalMedia(key: key, directory: externalMediaDirectory)
            }
        }
        if let externalMediaDirectory, let series = object["series"] as? [[String: Any]] {
            for rawValue in series.compactMap({ $0["relatedScreenshotData"] }) {
                guard let marker = rawValue as? String, let key = key(fromMarker: marker), media[key] == nil else { continue }
                media[key] = try externalMedia(key: key, directory: externalMediaDirectory)
            }
        }

        if let references = object["coverImages"] as? [String: Any] {
            var coverImages: [String: String] = [:]
            for (url, rawValue) in references {
                guard let value = rawValue as? String else { throw Error.missingMedia }
                guard let key = key(fromMarker: value) else {
                    guard Data(base64Encoded: value) != nil else { throw Error.missingMedia }
                    coverImages[url] = value
                    continue
                }
                guard let data = media[key] else {
                    throw Error.missingMedia
                }
                coverImages[url] = data.base64EncodedString()
            }
            object["coverImages"] = coverImages
        }

        if var series = object["series"] as? [[String: Any]] {
            for index in series.indices {
                guard let marker = series[index]["relatedScreenshotData"] as? String,
                      let key = key(fromMarker: marker) else { continue }
                guard let data = media[key] else { throw Error.missingMedia }
                series[index]["relatedScreenshotData"] = data.base64EncodedString()
            }
            object["series"] = series
        }

        let restoredJSON = try JSONSerialization.data(withJSONObject: object, options: [])
        return Decoded(archive: try LibraryBackupArchive.decode(restoredJSON))
    }

    private static func externalMedia(key: String, directory: URL) throws -> Data {
        let url = directory.appendingPathComponent(key, isDirectory: false)
        var coordinatedData: Data?
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(
            readingItemAt: url,
            options: .withoutChanges,
            error: &coordinationError
        ) { coordinatedURL in
            coordinatedData = try? Data(contentsOf: coordinatedURL, options: .mappedIfSafe)
        }
        let data = coordinatedData
            ?? (try? Data(contentsOf: url, options: .mappedIfSafe))
        guard let data else {
            if let coordinationError { throw coordinationError }
            throw Error.missingMedia
        }
        guard mediaKey(for: data) == key else { throw Error.missingMedia }
        return data
    }

    private static func checkedLength(_ value: UInt64) throws -> Int {
        guard value <= UInt64(Int.max) else { throw Error.invalidContainer }
        return Int(value)
    }

    private static func jsonObject(from data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Error.invalidContainer
        }
        return object
    }

    private static func mediaKey(for data: Data) -> String {
        "media-" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func marker(for key: String) -> String { "@media:\(key)" }

    private static func key(fromMarker marker: String) -> String? {
        guard marker.hasPrefix("@media:") else { return nil }
        return String(marker.dropFirst("@media:".count))
    }

    private static func append(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value >> 8))
        data.append(UInt8(value & 0xff))
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        for shift in stride(from: 24, through: 0, by: -8) {
            data.append(UInt8((value >> UInt32(shift)) & 0xff))
        }
    }

    private static func append(_ value: UInt64, to data: inout Data) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> UInt64(shift)) & 0xff))
        }
    }

    private static func readUInt16(from data: Data, offset: inout Int) throws -> UInt16 {
        let bytes = try readData(length: 2, from: data, offset: &offset)
        return (UInt16(bytes[bytes.startIndex]) << 8) | UInt16(bytes[bytes.startIndex + 1])
    }

    private static func readUInt32(from data: Data, offset: inout Int) throws -> UInt32 {
        let bytes = try readData(length: 4, from: data, offset: &offset)
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func readUInt64(from data: Data, offset: inout Int) throws -> UInt64 {
        let bytes = try readData(length: 8, from: data, offset: &offset)
        return bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }

    private static func readData(length: Int, from data: Data, offset: inout Int) throws -> Data {
        guard length >= 0, offset <= data.count, length <= data.count - offset else {
            throw Error.invalidContainer
        }
        defer { offset += length }
        return data.subdata(in: offset..<(offset + length))
    }

    enum Error: LocalizedError {
        case invalidContainer
        case missingMedia

        var errorDescription: String? {
            switch self {
            case .invalidContainer: return "便携备份文件格式无效或已损坏。"
            case .missingMedia: return "便携备份缺少媒体文件，未导入任何数据。"
            }
        }
    }
}
