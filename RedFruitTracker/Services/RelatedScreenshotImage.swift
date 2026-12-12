import AVFoundation
import Foundation
import Photos
import ImageIO
@preconcurrency import UIKit
import UniformTypeIdentifiers

struct RelatedScreenshotAttachment: Codable, Equatable, Sendable {
    /// Exact bytes from the selected source file. Keep derived previews in `previewData`.
    let data: Data
    var filename: String?
    var previewData: Data? = nil
    var pairedVideo: Data?
    var pairedVideoFilename: String?
    var durationSeconds: Double?

    init(
        data: Data,
        filename: String? = nil,
        previewData: Data? = nil,
        pairedVideo: Data? = nil,
        pairedVideoFilename: String? = nil,
        durationSeconds: Double? = nil
    ) {
        self.data = data
        self.filename = filename
        self.previewData = previewData
        self.pairedVideo = pairedVideo
        self.pairedVideoFilename = pairedVideoFilename
        self.durationSeconds = durationSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case data
        case filename
        case previewData
        case pairedVideo
        case pairedVideoFilename
        case durationSeconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        data = try container.decode(Data.self, forKey: .data)
        filename = try container.decodeIfPresent(String.self, forKey: .filename)
        previewData = try container.decodeIfPresent(Data.self, forKey: .previewData)
        pairedVideo = try container.decodeIfPresent(Data.self, forKey: .pairedVideo)
        pairedVideoFilename = try container.decodeIfPresent(String.self, forKey: .pairedVideoFilename)
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
    }

    static let maximumFileSize = 512 * 1024 * 1024
    static let maximumFilesSize = 512 * 1024 * 1024

    var fileSize: Int { filename == nil ? 0 : data.count + (pairedVideo?.count ?? 0) }
    var fileCount: Int { pairedVideo == nil ? 1 : 2 }
    var previewIdentity: String {
        var hasher = Hasher()
        hasher.combine(filename)
        hasher.combine(data.count)
        hasher.combine(data.prefix(512))
        hasher.combine(data.suffix(512))
        hasher.combine(previewData?.count ?? 0)
        hasher.combine(pairedVideoFilename)
        hasher.combine(pairedVideo?.count ?? 0)
        hasher.combine(durationSeconds)
        if let pairedVideo {
            hasher.combine(pairedVideo.prefix(256))
            hasher.combine(pairedVideo.suffix(256))
        }
        return String(hasher.finalize())
    }
    var isVideo: Bool {
        guard let filename else { return false }
        return UTType(filenameExtension: URL(fileURLWithPath: filename).pathExtension)?.conforms(to: .movie) == true
    }

    var displayAspectRatio: CGFloat {
        RelatedScreenshotImage.displayAspectRatio(for: self)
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
        guard let filename = filename ?? Self.imageFilename(for: data) else { return [] }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = try Self.write(data, name: filename, in: directory)
        guard let pairedVideo else { return [file] }
        let pairedName = pairedVideoFilename
            ?? "\(URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent)-paired.mov"
        let video = try Self.write(pairedVideo, name: pairedName, in: directory)
        return [file, video]
    }

    private static func imageFilename(for data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let sourceType = CGImageSourceGetType(source),
              let type = UTType(sourceType as String),
              type.conforms(to: .image),
              let extensionName = type.preferredFilenameExtension else {
            return nil
        }
        return "related-image.\(extensionName)"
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
            return "单部作品的媒体文件最多 512 MB。"
        case .filesTooLarge:
            return "这部作品的原始附件合计最多 512 MB。"
        }
    }
}

enum RelatedScreenshotImage {
    private static let maxDimension: CGFloat = 1600
    private static let aspectRatioCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 256
        return cache
    }()
    private static let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()
    static let maximumCount = 100
    private static let archiveMagic = Data("RFT_SCREENSHOTS_V1\n".utf8)
    private static let attachmentArchiveMagic = Data("RFT_SCREENSHOTS_V2\n".utf8)

    static func displayAspectRatio(for attachment: RelatedScreenshotAttachment) -> CGFloat {
        if attachment.isVideo { return 16.0 / 9.0 }
        let key = attachment.previewIdentity as NSString
        if let cachedRatio = aspectRatioCache.object(forKey: key) {
            return CGFloat(cachedRatio.doubleValue)
        }

        let ratio: CGFloat
        if let source = CGImageSourceCreateWithData(attachment.data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
           width > 0, height > 0 {
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            ratio = (4...8).contains(orientation) ? height / width : width / height
        } else {
            ratio = 0.72
        }
        aspectRatioCache.setObject(NSNumber(value: Double(ratio)), forKey: key)
        return ratio
    }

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

    static func image(from data: Data, maximumPixelSize: Int = 1600) -> UIImage? {
        image(from: data, maximumPixelSize: maximumPixelSize, cacheKey: nil)
    }

    static func image(from attachment: RelatedScreenshotAttachment, maximumPixelSize: Int = 560) -> UIImage? {
        image(
            from: attachment.previewData ?? attachment.data,
            maximumPixelSize: maximumPixelSize,
            cacheKey: attachment.previewIdentity
        )
    }

    static func fullResolutionImage(from attachment: RelatedScreenshotAttachment) -> UIImage? {
        let data = attachment.previewData ?? attachment.data
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            return image(from: attachment)
        }

        return image(
            from: data,
            maximumPixelSize: max(width, height),
            cacheKey: "\(attachment.previewIdentity)-full"
        )
    }

    static func attachmentPreservingOriginalImage(data: Data, filename: String) -> RelatedScreenshotAttachment {
        RelatedScreenshotAttachment(data: data, filename: filename)
    }

    private static func image(from data: Data, maximumPixelSize: Int, cacheKey: String?) -> UIImage? {
        let key = cacheKey.map { "\($0)-\(maximumPixelSize)" } as NSString?
        if let key, let cached = thumbnailCache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
              ] as CFDictionary) else { return nil }
        let thumbnail = UIImage(cgImage: image)
        if let key {
            thumbnailCache.setObject(
                thumbnail,
                forKey: key,
                cost: image.bytesPerRow * image.height
            )
        }
        return thumbnail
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
            guard let image = resources.first(where: { $0.type == .photo })
                    ?? resources.first(where: { $0.type == .fullSizePhoto }),
                  let video = resources.first(where: { $0.type == .pairedVideo })
                    ?? resources.first(where: { $0.type == .fullSizePairedVideo }) else {
                throw RelatedScreenshotImageError.invalidImage
            }
            var attachment = RelatedScreenshotAttachment(
                data: try await data(for: image), filename: image.originalFilename,
                pairedVideo: try await data(for: video), pairedVideoFilename: video.originalFilename
            )
            attachment.durationSeconds = await videoDuration(
                from: attachment.pairedVideo ?? Data(),
                filename: attachment.pairedVideoFilename
            )
            guard attachment.fileSize <= RelatedScreenshotAttachment.maximumFileSize else {
                throw RelatedScreenshotImageError.fileTooLarge
            }
            if attachment.pairedVideoFilename == attachment.filename {
                let base = URL(fileURLWithPath: image.originalFilename).deletingPathExtension().lastPathComponent
                attachment.pairedVideoFilename = "\(base)-paired.\(URL(fileURLWithPath: video.originalFilename).pathExtension.isEmpty ? "mov" : URL(fileURLWithPath: video.originalFilename).pathExtension)"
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
            guard data.count <= RelatedScreenshotAttachment.maximumFileSize else {
                throw RelatedScreenshotImageError.fileTooLarge
            }
            let extensionName = type.preferredFilenameExtension ?? "image"
            let base = provider.suggestedName ?? "照片"
            let filename = URL(fileURLWithPath: base).pathExtension.isEmpty ? "\(base).\(extensionName)" : base
            return attachmentPreservingOriginalImage(data: data, filename: filename)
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
            return .init(
                data: data,
                filename: filename,
                previewData: await videoThumbnail(from: data),
                durationSeconds: await videoDuration(from: data, filename: filename)
            )
        }
        throw RelatedScreenshotImageError.invalidImage
    }

    static func addingVideoThumbnail(
        to attachment: RelatedScreenshotAttachment
    ) async -> RelatedScreenshotAttachment {
        var updated = attachment
        if attachment.isVideo, attachment.previewData == nil,
           let previewData = await videoThumbnail(from: attachment.data) {
            updated.previewData = previewData
        }
        if updated.durationSeconds == nil {
            let data = updated.isVideo ? updated.data : (updated.pairedVideo ?? Data())
            let filename = updated.isVideo ? updated.filename : updated.pairedVideoFilename
            if !data.isEmpty {
                updated.durationSeconds = await videoDuration(from: data, filename: filename)
            }
        }
        return updated
    }

    static func durationText(for seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds.rounded())
        let minutes = total / 60
        let remaining = total % 60
        if minutes > 0 { return String(format: "%d:%02d", minutes, remaining) }
        return String(format: "0:%02d", remaining)
    }

    private static func videoDuration(from data: Data, filename: String?) async -> Double? {
        guard !data.isEmpty else { return nil }
        return await Task.detached(priority: .utility) {
            let extensionName = filename.map { URL(fileURLWithPath: $0).pathExtension }
                .flatMap { $0.isEmpty ? nil : $0 } ?? "mov"
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("rft-duration-\(UUID().uuidString).\(extensionName)")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                try data.write(to: file, options: .atomic)
                let duration = AVAsset(url: file).duration.seconds
                return duration.isFinite && duration >= 0 ? duration : nil
            } catch {
                return nil
            }
        }.value
    }

    private static func videoThumbnail(from data: Data) async -> Data? {
        // This JPEG is a disposable preview. The original video stays in attachment.data.
        await Task.detached(priority: .utility) {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("rft-video-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                try data.write(to: file, options: .atomic)
                let asset = AVAsset(url: file)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
                let image = try generator.copyCGImage(
                    at: CMTime(seconds: 0.1, preferredTimescale: 600),
                    actualTime: nil
                )
                let output = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(
                    output,
                    UTType.jpeg.identifier as CFString,
                    1,
                    nil
                ) else { return nil }
                CGImageDestinationAddImage(
                    destination,
                    image,
                    [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary
                )
                guard CGImageDestinationFinalize(destination) else { return nil }
                return output as Data
            } catch {
                return nil
            }
        }.value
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

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rft-photos-\(UUID().uuidString)", isDirectory: true)
        let urls = try attachment.stage(in: directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        guard let primaryURL = urls.first else {
            throw RelatedScreenshotImageError.invalidImage
        }
        let pairedVideoURL = attachment.pairedVideo == nil ? nil : urls.dropFirst().first
        guard attachment.pairedVideo == nil || pairedVideoURL != nil else {
            throw RelatedScreenshotImageError.invalidImage
        }

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            if attachment.isVideo {
                request.addResource(
                    with: .video,
                    fileURL: primaryURL,
                    options: Self.resourceOptions(for: attachment.filename)
                )
            } else {
                request.addResource(
                    with: .photo,
                    fileURL: primaryURL,
                    options: Self.resourceOptions(for: attachment.filename)
                )
            }
            if let pairedVideoURL {
                request.addResource(
                    with: .pairedVideo,
                    fileURL: pairedVideoURL,
                    options: Self.resourceOptions(for: attachment.pairedVideoFilename)
                )
            }
        }
    }

    private static func resourceOptions(for filename: String?) -> PHAssetResourceCreationOptions {
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = filename
        return options
    }

    static func canSaveToPhotos(_ attachment: RelatedScreenshotAttachment) -> Bool {
        if attachment.pairedVideo != nil || attachment.isVideo { return true }
        guard let source = CGImageSourceCreateWithData(attachment.data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return false }
        return UTType(type as String)?.conforms(to: .image) == true
    }
}
