import Foundation
import Photos
import ImageIO
import UIKit
import UniformTypeIdentifiers

struct RelatedScreenshotAttachment: Codable, Equatable, Sendable {
    let data: Data
    var filename: String?
    var pairedVideo: Data?
    var pairedVideoFilename: String?

    static let maximumFileSize = 50 * 1024 * 1024
    static let maximumFilesSize = 100 * 1024 * 1024

    var fileSize: Int { filename == nil ? 0 : data.count + (pairedVideo?.count ?? 0) }
    var fileCount: Int { pairedVideo == nil ? 1 : 2 }
    var isVideo: Bool {
        guard let filename else { return false }
        return UTType(filenameExtension: URL(fileURLWithPath: filename).pathExtension)?.conforms(to: .movie) == true
    }

    var displayAspectRatio: CGFloat {
        guard !isVideo, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0 else {
            return isVideo ? 16.0 / 9.0 : 0.72
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (4...8).contains(orientation) ? height / width : width / height
    }

    static func readFile(at url: URL) throws -> Self {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<Self, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
            result = Result {
                let values = try readableURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
                guard let size = values.fileSize, size <= maximumFileSize else {
                    throw RelatedScreenshotImageError.fileTooLarge
                }
                let data = try Data(contentsOf: readableURL)
                guard data.count <= maximumFileSize else { throw RelatedScreenshotImageError.fileTooLarge }
                return Self(data: data, filename: url.lastPathComponent)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    func stage(in directory: URL) throws -> [URL] {
        guard let filename else { return [] }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = try Self.write(data, name: filename, in: directory)
        guard let pairedVideo, let pairedVideoFilename else { return [file] }
        let video = try Self.write(pairedVideo, name: pairedVideoFilename, in: directory)
        return [file, video]
    }

    private static func write(_ data: Data, name: String, in directory: URL) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let url = directory.appendingPathComponent(name, isDirectory: false)
        try data.write(to: url, options: .atomic)
        return url
    }
}

enum RelatedScreenshotImageError: LocalizedError {
    case invalidImage
    case photoLibraryDenied
    case fileTooLarge
    case filesTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取这张图片。"
        case .photoLibraryDenied:
            return "没有获得保存到设备相册的权限。"
        case .fileTooLarge:
            return "单个附件最多 50 MB。"
        case .filesTooLarge:
            return "这部作品的原始附件合计最多 100 MB。"
        }
    }
}

enum RelatedScreenshotImage {
    private static let maxDimension: CGFloat = 1600
    static let maximumCount = 100
    private static let archiveMagic = Data("RFT_SCREENSHOTS_V1\n".utf8)
    private static let attachmentArchiveMagic = Data("RFT_SCREENSHOTS_V2\n".utf8)

    static func attachments(from storedData: Data?) -> [RelatedScreenshotAttachment] {
        guard let storedData, !storedData.isEmpty else { return [] }
        if storedData.starts(with: attachmentArchiveMagic) {
            let payload = storedData.dropFirst(attachmentArchiveMagic.count)
            return (try? PropertyListDecoder().decode([RelatedScreenshotAttachment].self, from: Data(payload))) ?? []
        }
        guard storedData.starts(with: archiveMagic) else { return [.init(data: storedData)] }
        let payload = storedData.dropFirst(archiveMagic.count)
        let images = (try? PropertyListDecoder().decode([Data].self, from: Data(payload))) ?? []
        return images.map { .init(data: $0) }
    }

    static func archivedData(from attachments: [RelatedScreenshotAttachment]) throws -> Data? {
        guard !attachments.isEmpty else { return nil }
        if attachments.allSatisfy({ $0.filename == nil }) {
            return archiveMagic + (try PropertyListEncoder().encode(attachments.map(\.data)))
        }
        return attachmentArchiveMagic + (try PropertyListEncoder().encode(attachments))
    }

    static func normalizedData(from data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            normalize(data)
        }.value
    }

    private static func normalize(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension)
                ] as CFDictionary
              ) else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static func image(from data: Data, maximumPixelSize: Int = 1600) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    static func attachment(from provider: NSItemProvider) async throws -> RelatedScreenshotAttachment {
        if provider.canLoadObject(ofClass: PHLivePhoto.self) {
            let livePhoto: PHLivePhoto = try await withCheckedThrowingContinuation { continuation in
                let objectClass: any NSItemProviderReading.Type = PHLivePhoto.self
                _ = provider.loadObject(ofClass: objectClass) { object, error in
                    if let photo = object as? PHLivePhoto {
                        continuation.resume(returning: photo)
                    } else {
                        continuation.resume(throwing: error ?? RelatedScreenshotImageError.invalidImage)
                    }
                }
            }
            let resources = PHAssetResource.assetResources(for: livePhoto)
            guard let image = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }),
                  let video = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) else {
                throw RelatedScreenshotImageError.invalidImage
            }
            var attachment = RelatedScreenshotAttachment(
                data: try await data(for: image), filename: image.originalFilename,
                pairedVideo: try await data(for: video), pairedVideoFilename: video.originalFilename
            )
            guard attachment.fileSize <= RelatedScreenshotAttachment.maximumFileSize else {
                throw RelatedScreenshotImageError.fileTooLarge
            }
            if attachment.pairedVideoFilename == attachment.filename {
                attachment.pairedVideoFilename = "LivePhoto.mov"
            }
            return attachment
        }

        if provider.registeredContentTypes.contains(where: { $0.conforms(to: .livePhoto) }) {
            throw RelatedScreenshotImageError.invalidImage
        }

        if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) }) {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                    if let data {
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(throwing: error ?? RelatedScreenshotImageError.invalidImage)
                    }
                }
            }
            if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
               let normalized = await normalizedData(from: data) {
                return .init(data: normalized)
            }
            guard data.count <= RelatedScreenshotAttachment.maximumFileSize else {
                throw RelatedScreenshotImageError.fileTooLarge
            }
            let extensionName = type.preferredFilenameExtension ?? "image"
            let base = provider.suggestedName ?? "照片"
            let filename = URL(fileURLWithPath: base).pathExtension.isEmpty ? "\(base).\(extensionName)" : base
            return .init(data: data, filename: filename)
        }
        if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .movie) }) {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    do {
                        guard let url else {
                            throw error ?? RelatedScreenshotImageError.invalidImage
                        }
                        let data = try Data(contentsOf: url)
                        guard data.count <= RelatedScreenshotAttachment.maximumFileSize else {
                            throw RelatedScreenshotImageError.fileTooLarge
                        }
                        continuation.resume(returning: data)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            let base = provider.suggestedName ?? "视频"
            let filename = URL(fileURLWithPath: base).pathExtension.isEmpty
                ? "\(base).\(type.preferredFilenameExtension ?? "mov")" : base
            return .init(data: data, filename: filename)
        }
        throw RelatedScreenshotImageError.invalidImage
    }

    private static func data(for resource: PHAssetResource) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= RelatedScreenshotAttachment.maximumFileSize else {
            throw RelatedScreenshotImageError.fileTooLarge
        }
        return try Data(contentsOf: file)
    }

    static func saveToPhotos(_ attachment: RelatedScreenshotAttachment) async throws {
        let status = await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
        guard status == .authorized || status == .limited else {
            throw RelatedScreenshotImageError.photoLibraryDenied
        }

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            if attachment.isVideo {
                request.addResource(with: .video, data: attachment.data, options: nil)
            } else {
                request.addResource(with: .photo, data: attachment.data, options: nil)
            }
            if let video = attachment.pairedVideo {
                request.addResource(with: .pairedVideo, data: video, options: nil)
            }
        }
    }

    static func canSaveToPhotos(_ attachment: RelatedScreenshotAttachment) -> Bool {
        if attachment.filename == nil || attachment.pairedVideo != nil || attachment.isVideo { return true }
        guard let source = CGImageSourceCreateWithData(attachment.data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return false }
        return UTType(type as String)?.conforms(to: .image) == true
    }
}
