import XCTest
import SwiftData
import UIKit
@testable import RedFruitTracker

final class LibraryModelTests: XCTestCase {
    func testImageAttachmentKeepsOriginalBytesAndCreatesNoReplacementPreview() {
        let originalData = Data((0..<1_500_000).map { UInt8($0 % 251) })
        let attachment = RelatedScreenshotImage.attachmentPreservingOriginalImage(
            data: originalData,
            filename: "original-screenshot.heic"
        )

        XCTAssertEqual(attachment.data, originalData)
        XCTAssertEqual(attachment.filename, "original-screenshot.heic")
        XCTAssertNil(attachment.previewData)
    }

    func testRelatedScreenshotArchivePreservesOriginalAndPairedMediaBytes() throws {
        let photoData = Data((0..<1_500_000).map { UInt8($0 % 251) })
        let pairedVideoData = Data((0..<1_000_000).map { UInt8(($0 * 7) % 251) })
        let attachment = RelatedScreenshotAttachment(
            data: photoData,
            filename: "original-live-photo.heic",
            pairedVideo: pairedVideoData,
            pairedVideoFilename: "original-live-photo-paired.mov"
        )

        let archivedData = try XCTUnwrap(RelatedScreenshotImage.archivedData(from: [attachment]))
        XCTAssertEqual(RelatedScreenshotImage.attachments(from: archivedData), [attachment])
    }

    func testRelatedScreenshotAspectRatioUsesImageDimensionsWithoutChangingSourceBytes() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4))
        let originalData = renderer.pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
        let attachment = RelatedScreenshotAttachment(data: originalData, filename: "wide.png")

        XCTAssertEqual(attachment.displayAspectRatio, 2, accuracy: 0.01)
        XCTAssertEqual(attachment.displayAspectRatio, 2, accuracy: 0.01)
        XCTAssertEqual(attachment.data, originalData)
    }

    func testPhotoSaveUsesOriginalFileResourcesForAllMediaKinds() {
        XCTAssertTrue(RelatedScreenshotImage.canSaveToPhotos(
            RelatedScreenshotAttachment(data: Data([1, 2, 3]), filename: "clip.mp4")
        ))
        XCTAssertTrue(RelatedScreenshotImage.canSaveToPhotos(
            RelatedScreenshotAttachment(
                data: Data([4, 5, 6]),
                filename: "live.heic",
                pairedVideo: Data([7, 8, 9]),
                pairedVideoFilename: "live-paired.mov"
            )
        ))
    }

    func testStagingMediaForPhotoSavePreservesEveryByteAndFilename() throws {
        let photo = Data([1, 4, 9, 16])
        let video = Data([25, 36, 49, 64])
        let attachment = RelatedScreenshotAttachment(
            data: photo,
            filename: "live.heic",
            pairedVideo: video,
            pairedVideoFilename: "live-paired.mov"
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rft-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let urls = try attachment.stage(in: directory)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["live.heic", "live-paired.mov"])
        XCTAssertEqual(try Data(contentsOf: urls[0]), photo)
        XCTAssertEqual(try Data(contentsOf: urls[1]), video)
    }

    func testLegacyImageWithoutFilenameCanBeStagedForPhotosWithoutChangingBytes() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2))
        let originalData = renderer.pngData { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let attachment = RelatedScreenshotAttachment(data: originalData)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rft-legacy-image-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertTrue(RelatedScreenshotImage.canSaveToPhotos(attachment))
        let urls = try attachment.stage(in: directory)
        XCTAssertEqual(urls.count, 1)
        XCTAssertEqual(urls.first?.pathExtension.lowercased(), "png")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(urls.first)), originalData)
    }

    func testRelatedIPGroupKeepsExistingGroupOrCreatesStableOne() {
        XCTAssertEqual(
            RelatedIPGroup.key(existingKey: "  novel-series  ", sourceSeriesID: "series-1"),
            "novel-series"
        )
        XCTAssertEqual(
            RelatedIPGroup.key(existingKey: "  ", sourceSeriesID: "series-1"),
            "related-ip:series-1"
        )
    }

    @MainActor
    func testDisabledCloudBackupNeverTouchesCloudKitAndKeepsLocalData() async throws {
        let schema = Schema([SeriesRecord.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        context.insert(SeriesRecord(sourceSeriesID: "local-only", title: "本机记录"))
        try context.save()

        let coordinator = CloudKitBackupCoordinator(cloudKitEnabled: false)
        await coordinator.start(context: context)
        await coordinator.manualSync(context: context)

        XCTAssertEqual(coordinator.state, .unavailable(CloudBackupRuntimePolicy.disabledMessage))
        XCTAssertEqual(try context.fetch(FetchDescriptor<SeriesRecord>()).map(\.title), ["本机记录"])
    }

    @MainActor
    func testLibraryBackupArchiveRoundTripsAllLocalRecords() throws {
        let schema = Schema([
            SeriesRecord.self,
            SeasonRecord.self,
            EpisodeRecord.self,
            PersonalRecord.self,
            OfficialSnapshot.self,
            ImportInboxItem.self,
            UpdateNotificationRecord.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let originalMedia = RelatedScreenshotAttachment(
            data: Data((0..<1_500_000).map { UInt8($0 % 251) }),
            filename: "original-live-photo.heic",
            pairedVideo: Data((0..<1_000_000).map { UInt8(($0 * 7) % 251) }),
            pairedVideoFilename: "original-live-photo.mov"
        )
        let originalMediaData = try XCTUnwrap(RelatedScreenshotImage.archivedData(from: [originalMedia]))

        let series = SeriesRecord(
            sourceSeriesID: "backup-series",
            title: "备份作品",
            sourceURL: "https://example.com/series",
            coverURL: "https://example.com/poster.jpg",
            relatedScreenshotData: originalMediaData,
            intro: "简介",
            tagsText: "穿越,校园",
            officialRating: 8.8,
            officialHeatText: "3600万",
            completionStatus: SeriesCompletionStatus.ongoing.rawValue,
            relatedIPKey: "related-ip:backup-series",
            createdAt: date,
            updatedAt: date
        )
        let season = SeasonRecord(
            sourceSeriesID: series.sourceSeriesID,
            seasonNumber: 1,
            title: "第1季",
            episodeCount: 12,
            sourceURL: series.sourceURL,
            myRating: 8.5,
            review: "节奏不错"
        )
        season.updatedAt = date
        let episode = EpisodeRecord(
            sourceVid: "backup-series#s1#e1",
            sourceSeriesID: series.sourceSeriesID,
            seasonNumber: 1,
            episodeNumber: 1,
            title: "第1集",
            webURL: "https://example.com/episode/1",
            isWatched: true,
            watchedAt: date
        )
        let personal = PersonalRecord(sourceSeriesID: series.sourceSeriesID)
        personal.currentSeasonNumber = 1
        personal.currentEpisodeNumber = 1
        personal.myRating = 9.1
        personal.review = "我的点评"
        personal.localShelfState = ShelfState.watching.rawValue
        personal.followsUpdates = true
        personal.followedAt = date
        personal.viewingStatusChangedAt = date
        personal.nextSeasonDate = date.addingTimeInterval(86_400)
        personal.updatedAt = date
        let snapshot = OfficialSnapshot(sourceSeriesID: series.sourceSeriesID, capturedAt: date)
        snapshot.officialHeatScore = 36_000_000
        snapshot.seasonCount = 1
        snapshot.episodeCount = 12
        let inbox = ImportInboxItem(originalURL: series.sourceURL!, status: "imported")
        inbox.importedAt = date
        let notification = UpdateNotificationRecord(
            sourceSeriesID: series.sourceSeriesID,
            title: series.title,
            scheduledAt: date.addingTimeInterval(86_400),
            isRead: true,
            createdAt: date
        )

        context.insert(series)
        context.insert(season)
        context.insert(episode)
        context.insert(personal)
        context.insert(snapshot)
        context.insert(inbox)
        context.insert(notification)
        try context.save()

        let archive = try LibraryBackupArchive.export(from: context, exportedAt: date)
        XCTAssertEqual(archive.recordCount, 7)
        XCTAssertEqual(archive.series.first?.relatedScreenshotData, originalMediaData)
        XCTAssertEqual(try LibraryBackupArchive.decode(archive.encodedData()), archive)

        let portableData = try PortableBackupArchive.encodedData(from: archive)
        let portable = try PortableBackupArchive.decode(portableData)
        XCTAssertEqual(portable.archive, archive)
        XCTAssertEqual(portable.archive.series.first?.relatedScreenshotData, originalMediaData)
        XCTAssertEqual(RelatedScreenshotImage.attachments(from: portable.archive.series.first?.relatedScreenshotData), [originalMedia])
    }

    func testPortableBackupManifestRestoresMediaFromSiblingFolder() throws {
        let coverURL = "https://example.com/backup-cover.jpg"
        let coverData = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let series = SeriesRecord(
            sourceSeriesID: "portable-sidecar-series",
            title: "带媒体的便携备份",
            coverURL: coverURL,
            relatedScreenshotData: Data([11, 22, 33, 44])
        )
        let baseArchive = LibraryBackupArchive(
            exportedAt: Date(timeIntervalSince1970: 1_800_000_100),
            series: [SeriesBackupRecord(series)],
            seasons: [],
            episodes: [],
            personalRecords: [],
            officialSnapshots: [],
            importInboxItems: [],
            updateNotifications: []
        )
        var archiveObject = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: baseArchive.encodedData()) as? [String: Any]
        )
        archiveObject["coverImages"] = [coverURL: coverData.base64EncodedString()]
        let archiveData = try JSONSerialization.data(withJSONObject: archiveObject)
        let archive = try LibraryBackupArchive.decode(archiveData)
        let manifestData = try PortableBackupArchive.encodedManifestData(from: archive)
        let parts = try PortableBackupArchive.sidecarParts(from: archive)

        let backupDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("rft-portable-sidecar-\(UUID().uuidString)", isDirectory: true)
        let mediaDirectory = backupDirectory.appendingPathComponent(
            BackupDestination.mediaFolderName,
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: backupDirectory) }
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        for (key, data) in parts.media {
            let mediaURL = mediaDirectory.appendingPathComponent(key)
            try data.write(to: mediaURL, options: .atomic)
            XCTAssertEqual(try Data(contentsOf: mediaURL), data)
        }
        XCTAssertEqual(parts.media.count, 2)

        let manifestObject = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: parts.manifest) as? [String: Any]
        )
        let coverReferences = try XCTUnwrap(manifestObject["coverImages"] as? [String: String])
        XCTAssertTrue(coverReferences[coverURL]?.hasPrefix("@media:") == true)
        let seriesManifest = try XCTUnwrap(manifestObject["series"] as? [[String: Any]])
        let screenshotReference = try XCTUnwrap(seriesManifest.first?["relatedScreenshotData"] as? String)
        XCTAssertTrue(screenshotReference.hasPrefix("@media:"))

        let restored = try PortableBackupArchive.decode(
            manifestData,
            externalMediaDirectory: mediaDirectory
        )

        XCTAssertEqual(parts.media.count, 2)
        XCTAssertEqual(restored.archive.series.first?.relatedScreenshotData, Data([11, 22, 33, 44]))
        XCTAssertEqual(try restored.archive.encodedData(), try archive.encodedData())
    }

    func testPortableBackupAcceptsLegacyInlineCoverImages() throws {
        let coverURL = "https://example.com/legacy-cover.jpg"
        let coverData = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let series = SeriesRecord(
            sourceSeriesID: "portable-legacy-inline-series",
            title: "旧版内嵌封面备份",
            coverURL: coverURL
        )
        let archive = LibraryBackupArchive(
            exportedAt: Date(timeIntervalSince1970: 1_800_000_200),
            series: [SeriesBackupRecord(series)],
            seasons: [],
            episodes: [],
            personalRecords: [],
            officialSnapshots: [],
            importInboxItems: [],
            updateNotifications: []
        )
        var object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: archive.encodedData()) as? [String: Any]
        )
        object["coverImages"] = [coverURL: coverData.base64EncodedString()]
        let legacyManifest = try JSONSerialization.data(withJSONObject: object)
        let expectedArchive = try LibraryBackupArchive.decode(legacyManifest)
        var portableData = Data("RFT_PORTABLE_BACKUP_V1\n".utf8)
        appendBigEndian(UInt64(legacyManifest.count), to: &portableData)
        portableData.append(legacyManifest)
        appendBigEndian(UInt32(0), to: &portableData)

        let restored = try PortableBackupArchive.decode(portableData)
        XCTAssertEqual(restored.archive, expectedArchive)
    }

    private func appendBigEndian(_ value: UInt32, to data: inout Data) {
        for shift in stride(from: 24, through: 0, by: -8) {
            data.append(UInt8((value >> UInt32(shift)) & 0xff))
        }
    }

    private func appendBigEndian(_ value: UInt64, to data: inout Data) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> UInt64(shift)) & 0xff))
        }
    }

    @MainActor
    func testLibraryBackupArchiveRestoresIntoEmptyContainer() throws {
        let schema = Schema([
            SeriesRecord.self,
            SeasonRecord.self,
            EpisodeRecord.self,
            PersonalRecord.self,
            OfficialSnapshot.self,
            ImportInboxItem.self,
            UpdateNotificationRecord.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let source = try ModelContainer(for: schema, configurations: [configuration])
        let sourceSeries = SeriesRecord(
            sourceSeriesID: "restore-series",
            title: "恢复作品",
            relatedScreenshotData: Data([9, 8, 7])
        )
        source.mainContext.insert(sourceSeries)
        try source.mainContext.save()
        let archive = try LibraryBackupArchive.export(from: source.mainContext)

        let destination = try ModelContainer(for: schema, configurations: [configuration])
        try archive.restore(into: destination.mainContext)
        try destination.mainContext.save()

        let restored = try destination.mainContext.fetch(FetchDescriptor<SeriesRecord>())
        XCTAssertEqual(restored.map(\.sourceSeriesID), ["restore-series"])
        XCTAssertEqual(restored.first?.title, "恢复作品")
        XCTAssertEqual(restored.first?.relatedScreenshotData, Data([9, 8, 7]))
    }

    @MainActor
    func testLibraryBackupArchiveReplacesMatchingRecordsAndRestoresSortPosition() throws {
        let schema = Schema([
            SeriesRecord.self,
            SeasonRecord.self,
            EpisodeRecord.self,
            PersonalRecord.self,
            OfficialSnapshot.self,
            ImportInboxItem.self,
            UpdateNotificationRecord.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let source = try ModelContainer(for: schema, configurations: [configuration])
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        let sourceSeries = (1...5).map { position in
            SeriesRecord(
                sourceSeriesID: "series-\(position)",
                title: "作品 \(position)",
                createdAt: baseDate.addingTimeInterval(Double(position) * 86_400)
            )
        }
        sourceSeries.forEach { source.mainContext.insert($0) }
        let restoredWorkID = "series-5"
        let restoredDate = baseDate.addingTimeInterval(5 * 86_400)
        let restoredWork = sourceSeries[4]
        restoredWork.relatedScreenshotData = Data([5, 4, 3, 2, 1])
        source.mainContext.insert(SeasonRecord(
            sourceSeriesID: restoredWorkID,
            seasonNumber: 2,
            title: "第2季",
            episodeCount: 18
        ))
        source.mainContext.insert(EpisodeRecord(
            sourceVid: "series-5#s2#e1",
            sourceSeriesID: restoredWorkID,
            seasonNumber: 2,
            episodeNumber: 1,
            title: "第1集",
            isWatched: true,
            watchedAt: restoredDate
        ))
        let restoredPersonal = PersonalRecord(sourceSeriesID: restoredWorkID)
        restoredPersonal.myRating = 8.7
        restoredPersonal.review = "重新看过"
        restoredPersonal.localShelfState = ShelfState.finished.rawValue
        source.mainContext.insert(restoredPersonal)
        let restoredSnapshot = OfficialSnapshot(sourceSeriesID: restoredWorkID, capturedAt: restoredDate)
        restoredSnapshot.officialHeatText = "3600万"
        source.mainContext.insert(restoredSnapshot)
        let duplicateSourceSnapshot = OfficialSnapshot(sourceSeriesID: restoredWorkID, capturedAt: restoredDate)
        duplicateSourceSnapshot.officialRatingCount = 321
        source.mainContext.insert(duplicateSourceSnapshot)
        source.mainContext.insert(ImportInboxItem(originalURL: "https://example.com/series-5", status: "imported"))
        source.mainContext.insert(UpdateNotificationRecord(
            sourceSeriesID: restoredWorkID,
            title: "作品 5",
            scheduledAt: restoredDate.addingTimeInterval(30 * 86_400)
        ))

        let backedUpPersonal = PersonalRecord(sourceSeriesID: "series-1")
        backedUpPersonal.review = "备份里的旧评价"
        source.mainContext.insert(backedUpPersonal)
        try source.mainContext.save()
        let archive = try LibraryBackupArchive.export(from: source.mainContext)
        XCTAssertEqual(archive.officialSnapshots.count, 1)
        XCTAssertEqual(archive.officialSnapshots.first?.officialHeatText, "3600万")
        XCTAssertEqual(archive.officialSnapshots.first?.officialRatingCount, 321)

        let duplicateBackupSnapshot = OfficialSnapshotBackupRecord(
            sourceSeriesID: restoredWorkID,
            capturedAt: restoredDate,
            reviewCount: 17
        )
        let legacyArchiveWithDuplicateSnapshot = LibraryBackupArchive(
            schemaVersion: archive.schemaVersion,
            exportedAt: archive.exportedAt,
            series: archive.series,
            seasons: archive.seasons,
            episodes: archive.episodes,
            personalRecords: archive.personalRecords,
            officialSnapshots: archive.officialSnapshots + [duplicateBackupSnapshot],
            importInboxItems: archive.importInboxItems,
            updateNotifications: archive.updateNotifications
        )
        let restorableArchive = try LibraryBackupArchive.decode(legacyArchiveWithDuplicateSnapshot.encodedData())

        let destination = try ModelContainer(for: schema, configurations: [configuration])
        for position in 1...4 {
            destination.mainContext.insert(SeriesRecord(
                sourceSeriesID: "series-\(position)",
                title: position == 1 ? "本机修改过的标题" : "作品 \(position)",
                createdAt: baseDate.addingTimeInterval(Double(position) * 86_400)
            ))
        }
        let localPersonal = PersonalRecord(sourceSeriesID: "series-1")
        localPersonal.review = "本机保留的评价"
        localPersonal.myRating = 6.4
        destination.mainContext.insert(localPersonal)
        try destination.mainContext.save()

        try restorableArchive.restore(into: destination.mainContext)
        try destination.mainContext.save()

        let restoredSeries = try destination.mainContext.fetch(FetchDescriptor<SeriesRecord>(
            sortBy: [
                SortDescriptor(\.createdAt, order: .reverse),
                SortDescriptor(\.sourceSeriesID)
            ]
        ))
        XCTAssertEqual(restoredSeries.map(\.sourceSeriesID), (1...5).reversed().map { "series-\($0)" })
        let restoredItem = try XCTUnwrap(restoredSeries.first)
        XCTAssertEqual(restoredItem.relatedScreenshotData, Data([5, 4, 3, 2, 1]))
        XCTAssertEqual(restoredItem.createdAt, restoredDate)

        let localItem = try XCTUnwrap(restoredSeries.first(where: { $0.sourceSeriesID == "series-1" }))
        XCTAssertEqual(localItem.title, "作品 1")
        let personalRecords = try destination.mainContext.fetch(FetchDescriptor<PersonalRecord>())
        XCTAssertEqual(personalRecords.first(where: { $0.sourceSeriesID == "series-1" })?.review, "备份里的旧评价")
        XCTAssertEqual(personalRecords.first(where: { $0.sourceSeriesID == "series-1" })?.myRating, 6.4)
        XCTAssertEqual(personalRecords.first(where: { $0.sourceSeriesID == restoredWorkID })?.review, "重新看过")
        XCTAssertEqual(try destination.mainContext.fetch(FetchDescriptor<SeasonRecord>()).map(\.sourceSeasonKey), ["series-5#2"])
        XCTAssertEqual(try destination.mainContext.fetch(FetchDescriptor<EpisodeRecord>()).map(\.sourceVid), ["series-5#s2#e1"])
        let snapshots = try destination.mainContext.fetch(FetchDescriptor<OfficialSnapshot>())
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.officialHeatText, "3600万")
        XCTAssertEqual(snapshots.first?.officialRatingCount, 321)
        XCTAssertEqual(snapshots.first?.reviewCount, 17)
        XCTAssertEqual(try destination.mainContext.fetch(FetchDescriptor<ImportInboxItem>()).map(\.originalURL), ["https://example.com/series-5"])
        XCTAssertEqual(try destination.mainContext.fetch(FetchDescriptor<UpdateNotificationRecord>()).count, 1)
    }

    @MainActor
    func testLibraryBackupArchiveRestoresWhenOnlyOrphanedRecordsRemain() throws {
        let schema = Schema([
            SeriesRecord.self,
            SeasonRecord.self,
            EpisodeRecord.self,
            PersonalRecord.self,
            OfficialSnapshot.self,
            ImportInboxItem.self,
            UpdateNotificationRecord.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let source = try ModelContainer(for: schema, configurations: [configuration])
        source.mainContext.insert(SeriesRecord(sourceSeriesID: "backup-series", title: "备份作品"))
        source.mainContext.insert(ImportInboxItem(originalURL: "shared-import-url", status: "imported"))
        source.mainContext.insert(UpdateNotificationRecord(
            sourceSeriesID: "backup-series",
            title: "备份作品",
            scheduledAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        try source.mainContext.save()
        let archive = try LibraryBackupArchive.export(from: source.mainContext)

        let destination = try ModelContainer(for: schema, configurations: [configuration])
        destination.mainContext.insert(ImportInboxItem(originalURL: "shared-import-url", status: "pending"))
        destination.mainContext.insert(ImportInboxItem(originalURL: "orphaned-import-url", status: "failed"))
        destination.mainContext.insert(UpdateNotificationRecord(
            sourceSeriesID: "backup-series",
            title: "旧通知",
            scheduledAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        destination.mainContext.insert(UpdateNotificationRecord(
            sourceSeriesID: "deleted-series",
            title: "已删除作品",
            scheduledAt: Date(timeIntervalSince1970: 1_700_000_100)
        ))
        try destination.mainContext.save()

        try archive.restore(into: destination.mainContext)
        try destination.mainContext.save()

        let restored = try destination.mainContext.fetch(FetchDescriptor<SeriesRecord>())
        let inboxItems = try destination.mainContext.fetch(FetchDescriptor<ImportInboxItem>())
        let notifications = try destination.mainContext.fetch(FetchDescriptor<UpdateNotificationRecord>())
        XCTAssertEqual(restored.map(\.sourceSeriesID), ["backup-series"])
        XCTAssertEqual(Set(inboxItems.map(\.originalURL)), Set(["shared-import-url", "orphaned-import-url"]))
        XCTAssertEqual(Set(notifications.map(\.sourceSeriesID)), Set(["backup-series", "deleted-series"]))
        XCTAssertEqual(notifications.first(where: { $0.sourceSeriesID == "backup-series" })?.title, "备份作品")
    }

    @MainActor
    func testEmptyLibraryBackupArchiveHasNoRecords() throws {
        let schema = Schema([SeriesRecord.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])

        let archive = try LibraryBackupArchive.export(from: container.mainContext)

        XCTAssertEqual(archive.recordCount, 0)
        XCTAssertTrue(archive.series.isEmpty)
    }

    func testTextDraftBufferDoesNotCommitEveryKeystroke() {
        var buffer = TextDraftBuffer("初始点评")

        for value in ["初始点评。", "初始点评。节", "初始点评。节奏", "初始点评。节奏很快"] {
            buffer.update(value)
        }

        XCTAssertEqual(buffer.committed, "初始点评")
        XCTAssertEqual(buffer.commit(), "初始点评。节奏很快")
        XCTAssertNil(buffer.commit())
    }

    func testBatchRefreshProgressTracksSuccessAndFailureWithoutExceedingTotal() {
        var progress = BatchRefreshProgress(total: 2)
        progress.record(success: true)
        progress.record(success: false)
        progress.record(success: true)

        XCTAssertEqual(progress.completed, 2)
        XCTAssertEqual(progress.succeeded, 1)
        XCTAssertEqual(progress.failed, 1)
    }

    func testSeriesKeepsExternalIdentifierAndMetadata() {
        let record = SeriesRecord(
            sourceSeriesID: "7680187265020070937",
            title: "测试漫剧",
            sourceURL: "https://example.com/series/7680187265020070937",
            coverURL: "https://example.com/cover.jpg",
            tagsText: "修仙,爽剧",
            officialRating: 9.0,
            officialHeatText: "6859万"
        )

        XCTAssertEqual(record.sourceSeriesID, "7680187265020070937")
        XCTAssertEqual(record.title, "测试漫剧")
        XCTAssertEqual(record.sourceURL, "https://example.com/series/7680187265020070937")
        XCTAssertEqual(record.coverURL, "https://example.com/cover.jpg")
        XCTAssertEqual(record.tagsText, "修仙,爽剧")
        XCTAssertEqual(record.officialRating, 9.0)
        XCTAssertEqual(record.officialHeatText, "6859万")
    }

    func testLegacyOfficialRatingTrendValuesCanBeClearedWithoutTouchingHeat() {
        let snapshot = OfficialSnapshot(sourceSeriesID: "series")
        snapshot.officialRating = 9.2
        snapshot.officialRatingCount = 1200
        snapshot.officialHeatScore = 36_000_000

        snapshot.clearLegacyRatingTrend()

        XCTAssertNil(snapshot.officialRating)
        XCTAssertNil(snapshot.officialRatingCount)
        XCTAssertEqual(snapshot.officialHeatScore, 36_000_000)
    }

    func testEpisodeProgressCanBeMarkedWatched() {
        let episode = EpisodeRecord(
            sourceVid: "vid-1",
            sourceSeriesID: "series-1",
            seasonNumber: 2,
            episodeNumber: 17
        )

        XCTAssertFalse(episode.isWatched)
        episode.isWatched = true
        episode.watchedAt = Date(timeIntervalSince1970: 123)

        XCTAssertTrue(episode.isWatched)
        XCTAssertEqual(episode.watchedAt, Date(timeIntervalSince1970: 123))
    }

    func testMixedShareTextExtractsURL() {
        let text = "我在红果漫剧看到一部不错的作品，分享给你：https://example.com/series/123?from=share。"

        XCTAssertEqual(
            URLExtractor.firstURL(in: text)?.absoluteString,
            "https://example.com/series/123?from=share"
        )
    }

    func testShareTextPreservesLoRoSSchemeParamsAndHTMLAmpersand() {
        let text = "https://kylin.hainanyuyue.com/LoRoS?schemeParams=%7B%22vid%22%3A%22123%22%7D&amp;from=share"

        XCTAssertEqual(
            URLExtractor.firstURL(in: text)?.absoluteString,
            "https://kylin.hainanyuyue.com/LoRoS?schemeParams=%7B%22vid%22%3A%22123%22%7D&from=share"
        )
    }

    func testTitleNormalizerRemovesRedFruitBranding() {
        XCTAssertEqual(TitleNormalizer.normalize("红果漫剧：《仙途归来》 - 红果"), "仙途归来")
        XCTAssertEqual(TitleNormalizer.normalize("《仙途归来》 | 红果短剧"), "仙途归来")
        XCTAssertEqual(TitleNormalizer.normalize("免费看片《仙途归来》"), "仙途归来")
        XCTAssertEqual(TitleNormalizer.normalize("女主全都坏掉免费观看《仙途归来》"), "仙途归来")
    }

    func testSeriesIdentityMergesChineseSeasonSuffixes() {
        let titles = [
            "天幕直播：古人每周来我家",
            "天幕直播：古人每周来我家第二季",
            "天幕直播：古人每周来我家第三季"
        ]

        XCTAssertEqual(
            Set(titles.compactMap { TitleNormalizer.seriesKey($0) }).count,
            1
        )
        XCTAssertEqual(
            TitleNormalizer.seriesTitle("天幕直播：古人每周来我家第二季"),
            "天幕直播：古人每周来我家"
        )
        XCTAssertEqual(TitleNormalizer.seasonNumber("天幕直播：古人每周来我家第二季"), 2)
        XCTAssertEqual(TitleNormalizer.seasonNumber("天幕直播：古人每周来我家第三季"), 3)
    }

    func testSeriesImportMatcherFindsExistingWorkByBaseTitle() {
        let firstURL = URL(string: "https://kylin.hainanyuyue.com/s/GXf3C13NXeQ/")!
        let secondURL = URL(string: "https://kylin.hainanyuyue.com/s/vOnryac5EoE/")!
        let firstIdentity = SeriesImportIdentity(title: "天幕直播：古人每周来我家", fallbackURL: firstURL)
        let secondIdentity = SeriesImportIdentity(title: "天幕直播：古人每周来我家第二季", fallbackURL: secondURL)
        let existing = SeriesRecord(
            sourceSeriesID: firstIdentity.sourceID,
            title: firstIdentity.baseTitle,
            sourceURL: firstURL.absoluteString
        )

        XCTAssertEqual(firstIdentity.sourceID, secondIdentity.sourceID)
        XCTAssertTrue(SeriesImportMatcher.matches(existing, identity: secondIdentity))
    }

    @MainActor
    func testSeriesRecordLookupUsesCanonicalIDAndFallsBackToExactBaseTitle() throws {
        let schema = Schema([SeriesRecord.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext

        let firstURL = URL(string: "https://example.com/series/first")!
        let firstIdentity = SeriesImportIdentity(title: "第一部漫剧", fallbackURL: firstURL)
        let canonicalRecord = SeriesRecord(
            sourceSeriesID: firstIdentity.sourceID,
            title: "被改过的显示名称"
        )
        let secondURL = URL(string: "https://example.com/series/second")!
        let secondIdentity = SeriesImportIdentity(title: "第二部漫剧第二季", fallbackURL: secondURL)
        let legacyRecord = SeriesRecord(
            sourceSeriesID: "legacy-second-series-id",
            title: secondIdentity.baseTitle
        )
        context.insert(canonicalRecord)
        context.insert(legacyRecord)
        try context.save()

        XCTAssertTrue(try SeriesRecordLookup.existing(matching: firstIdentity, in: context) === canonicalRecord)
        XCTAssertTrue(try SeriesRecordLookup.existing(matching: secondIdentity, in: context) === legacyRecord)
    }

    @MainActor
    func testSeriesRecordLookupFindsLegacySeasonSuffixedDisplayTitle() throws {
        let schema = Schema([SeriesRecord.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        let incomingURL = URL(string: "https://example.com/series/season-two")!
        let identity = SeriesImportIdentity(
            title: "星禾少女第二季",
            fallbackURL: incomingURL,
            sourceGroupID: "official-group-123"
        )
        let legacyRecord = SeriesRecord(
            sourceSeriesID: "legacy-season-one",
            title: "星禾少女第一季"
        )
        context.insert(legacyRecord)
        try context.save()

        XCTAssertTrue(try SeriesRecordLookup.existing(matching: identity, in: context) === legacyRecord)
    }

    func testThreeManjuSharePagesKeepTheirOwnSeasonMetadata() {
        let pages = [
            ("天幕直播：古人每周来我家", 148, "41878916", "脑洞,穿越,系统,都市", "GXf3C13NXeQ"),
            ("天幕直播：古人每周来我家第二季", 168, "51710454", "脑洞,穿越,系统,都市", "vOnryac5EoE"),
            ("天幕直播：古人每周来我家第三季", 176, "3339296", "快穿,历史脑洞,时空之旅", "r9o11qGv1Rc")
        ]

        for (title, episodeCount, popularity, tags, token) in pages {
            let html = manjuShareFixture(
                title: title,
                episodeCount: episodeCount,
                popularity: popularity,
                tags: tags
            )
            let baseURL = URL(string: "https://kylin.hainanyuyue.com/s/\(token)/")!
            let metadataTitle = HTMLMetadata.currentSeriesDetailValue(for: ["title"], in: html)
            let seasons = HTMLMetadata.seasons(in: html, baseURL: baseURL)

            XCTAssertEqual(metadataTitle, title)
            XCTAssertEqual(seasons.map(\.seasonNumber), [TitleNormalizer.seasonNumber(title) ?? 1])
            XCTAssertEqual(seasons.first?.episodeCount, episodeCount)
            XCTAssertEqual(
                HTMLMetadata.currentSeriesDetailValue(for: ["category_list"], in: html),
                tags
            )
            XCTAssertEqual(
                HTMLMetadata.currentSeriesDetailDecimalValue(for: ["popularity"], in: html),
                Double(popularity)
            )
        }
    }

    func testEpisodeProgressAcceptsOneCurrentEpisodeWithoutBuildingAGrid() {
        XCTAssertEqual(
            EpisodeProgressSupport.selectedEpisode(6, totalEpisodeCount: 79),
            6
        )
        XCTAssertEqual(
            EpisodeProgressSupport.selectedEpisode(999, totalEpisodeCount: 79),
            79
        )
        XCTAssertNil(EpisodeProgressSupport.selectedEpisode(0, totalEpisodeCount: 79))
        XCTAssertNil(EpisodeProgressSupport.selectedEpisode(6, totalEpisodeCount: 0))
    }

    func testEpisodeProgressSummaryOnlyShowsTheSeasonTotal() {
        XCTAssertEqual(
            EpisodeProgressSupport.summary(watchedCount: 4, totalEpisodeCount: 79),
            "已看 4 / 共79集"
        )
        XCTAssertEqual(
            EpisodeProgressSupport.summary(watchedCount: 0, totalEpisodeCount: 0),
            "集数待补"
        )
    }

    func testReportedSeasonEpisodeCountCanRecordDecreasesWithoutErasingMissingValues() {
        XCTAssertEqual(SeasonEpisodeCount.latest(existing: 152, reported: 125), 125)
        XCTAssertEqual(SeasonEpisodeCount.latest(existing: 125, reported: 0), 125)
        XCTAssertEqual(SeasonEpisodeCount.latest(existing: 125, reported: 0, observed: 9), 125)
        XCTAssertEqual(SeasonEpisodeCount.latest(existing: 0, reported: 0, observed: 9), 9)
    }

    func testRatingPresentationKeepsOfficialAndPersonalScoresSeparate() {
        XCTAssertEqual(RatingPresentation.officialText(8.8), "官方 8.8")
        XCTAssertEqual(RatingPresentation.officialText(nil), "官方暂无评分")
        XCTAssertEqual(RatingPresentation.personalText(4), "我的 4.0")
        XCTAssertNil(RatingPresentation.personalText(nil))
    }

    func testLegacyCharacterRatingsConvertToOverallScoresAndKeepFourDimensions() throws {
        let oldJSON = """
        {
          "maleLead": {
            "appearance": 8.0,
            "styling": 6.0,
            "personality": 9.0,
            "performance": 7.0
          },
          "femaleLead": {
            "appearance": 9.0,
            "styling": 8.0,
            "personality": null,
            "performance": 9.0
          },
          "femaleSupporting": {}
        }
        """
        let ratings = CharacterRatings.decode(oldJSON)
        let converted = ratings.visibleCharacters

        XCTAssertEqual(converted.map(\.name), ["男主", "女主"])
        XCTAssertEqual(converted.map(\.identity), ["男主", "女主"])
        XCTAssertEqual(converted[0].rating, 7.5)
        XCTAssertEqual(converted[0].legacyRatings?.appearance, 8.0)
        XCTAssertEqual(converted[0].legacyRatings?.styling, 6.0)
        XCTAssertEqual(converted[0].legacyRatings?.personality, 9.0)
        XCTAssertEqual(converted[0].legacyRatings?.performance, 7.0)
        XCTAssertEqual(converted[1].rating, 8.7)

        var migrated = ratings
        migrated.migrateLegacyRolesIfNeeded()
        migrated.characters[0].name = "旧男主记录"
        migrated.characters.append(CharacterReview(
            name: "新角色",
            identity: "NPC",
            rating: 9.0,
            review: "这段剧情里帮了主角。"
        ))
        let encoded = try XCTUnwrap(migrated.encodedJSON)
        let restored = CharacterRatings.decode(encoded)

        XCTAssertEqual(restored.visibleCharacters.map(\.name), ["旧男主记录", "女主", "新角色"])
        XCTAssertEqual(restored.visibleCharacters[0].rating, 7.5)
        XCTAssertEqual(restored.maleLead, ratings.maleLead)
        XCTAssertEqual(restored.femaleLead, ratings.femaleLead)
        XCTAssertEqual(restored.femaleSupporting, ratings.femaleSupporting)
        XCTAssertEqual(restored.ratedCharacters.count, 3)
    }

    func testDeletingAllConvertedLegacyEntriesDoesNotResurfaceThem() {
        let oldJSON = #"{"maleLead":{"appearance":8.0}}"#
        var ratings = CharacterRatings.decode(oldJSON)
        ratings.migrateLegacyRolesIfNeeded()
        ratings.characters.removeAll()

        let restored = CharacterRatings.decode(ratings.encodedJSON)
        XCTAssertTrue(restored.visibleCharacters.isEmpty)
        XCTAssertEqual(restored.maleLead.appearance, 8.0)
    }

    func testCharacterRatingsCanStoreMultipleIdentitiesAndUnratedEntries() {
        var ratings = CharacterRatings()
        ratings.characters = [
            CharacterReview(name: "主角", identity: "男主", rating: 8.5),
            CharacterReview(name: "NPC", identity: "NPC", review: "关键时刻出现。")
        ]

        let restored = CharacterRatings.decode(ratings.encodedJSON)

        XCTAssertEqual(restored.visibleCharacters.map(\.identity), ["男主", "NPC"])
        XCTAssertEqual(restored.ratedCharacters.map(\.name), ["主角"])
        XCTAssertEqual(restored.ratedCharacters.first?.rating, 8.5)
    }

    func testRatingScaleUsesTenPointTenthStepAndMigratesLegacyStars() {
        XCTAssertEqual(RatingScale.normalized(8.24), 8.2)
        XCTAssertEqual(RatingScale.normalized(8.26), 8.3)
        XCTAssertEqual(RatingScale.normalized(11), 10)
        XCTAssertEqual(RatingScale.normalized(-2), 0)
        XCTAssertEqual(RatingScale.normalized(.infinity), 0)
        XCTAssertEqual(RatingScale.fromLegacyFiveStar(4), 8)
        XCTAssertEqual(RatingScale.fromLegacyFiveStar(5), 10)
        XCTAssertEqual(RatingScale.fromLegacyFiveStar(8), 8)
    }

    func testLibrarySearchMatchesPlainTagsAndUsesHashForExactTags() {
        XCTAssertTrue(LibrarySearch.matches(
            title: "恋爱作品",
            tags: "修仙,恋爱",
            intro: "一段故事",
            query: "恋爱"
        ))
        XCTAssertTrue(LibrarySearch.matches(
            title: "无关作品",
            tags: "恋爱",
            intro: "没有关键词",
            query: "恋爱"
        ))
        XCTAssertTrue(LibrarySearch.matches(
            title: "无关作品",
            tags: "修仙,恋爱",
            intro: "没有关键词",
            query: "#恋爱"
        ))
        XCTAssertFalse(LibrarySearch.matches(
            title: "恋爱作品",
            tags: "修仙",
            intro: "没有关键词",
            query: "#恋爱"
        ))
        XCTAssertFalse(LibrarySearch.matches(
            title: "任何作品",
            tags: "任意标签",
            intro: "",
            query: "#  "
        ))
        XCTAssertTrue(LibrarySearch.matches(
            title: "作品名",
            tags: "修仙",
            intro: "简介内容",
            review: "男主建模很好看",
            query: "建模很好",
            scope: .review
        ))
        XCTAssertFalse(LibrarySearch.matches(
            title: "作品名",
            tags: "修仙",
            intro: "简介内容",
            review: "男主建模很好看",
            query: "建模很好",
            scope: .title
        ))
    }

    func testDroppedShelfStateIsAStableRawValue() {
        let personal = PersonalRecord(sourceSeriesID: "series-1")
        personal.localShelfState = "dropped"

        XCTAssertEqual(personal.localShelfState, "dropped")
        XCTAssertEqual(ShelfState.resolve(personal.localShelfState), .dropped)
        XCTAssertEqual(ShelfState.resolve(nil), .unstarted)
        XCTAssertEqual(ShelfState.watching.title, "观看中")
    }

    func testFollowUpdatesIsIndependentFromShelfState() {
        let personal = PersonalRecord(sourceSeriesID: "series-1")
        personal.localShelfState = "finished"
        personal.followsUpdates = true
        personal.followedAt = Date(timeIntervalSince1970: 123)

        XCTAssertEqual(ShelfState.resolve(personal.localShelfState), .finished)
        XCTAssertTrue(personal.followsUpdates)
        XCTAssertEqual(personal.followedAt, Date(timeIntervalSince1970: 123))
        XCTAssertEqual(LibraryFilter.followed.title, "追更")
        XCTAssertEqual(
            Array(LibraryFilter.allCases.filter { $0 != .all }.prefix(2)),
            [.appointments, .followed]
        )
    }

    func testTagStatisticsCountsEachWatchedWorkOnceAndSplitsMultipleTags() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 12))!
        let thisMonth = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2))!
        let lastMonth = calendar.date(from: DateComponents(year: 2026, month: 10, day: 31))!

        let first = SeriesRecord(sourceSeriesID: "first", title: "第一部", tagsText: "穿越,校园", createdAt: lastMonth)
        let second = SeriesRecord(sourceSeriesID: "second", title: "第二部", tagsText: "穿越", createdAt: lastMonth)
        let third = SeriesRecord(sourceSeriesID: "third", title: "第三部", tagsText: "校园", createdAt: lastMonth)
        let untagged = SeriesRecord(sourceSeriesID: "untagged", title: "未分类作品", createdAt: lastMonth)
        let old = SeriesRecord(
            sourceSeriesID: "old",
            title: "旧作品",
            tagsText: "都市",
            createdAt: lastMonth.addingTimeInterval(-366 * 86_400)
        )
        let episodes = [
            EpisodeRecord(sourceVid: "first-1", sourceSeriesID: "first", seasonNumber: 1, episodeNumber: 1, isWatched: true, watchedAt: thisMonth),
            EpisodeRecord(sourceVid: "first-2", sourceSeriesID: "first", seasonNumber: 1, episodeNumber: 2, isWatched: true, watchedAt: thisMonth.addingTimeInterval(86_400)),
            EpisodeRecord(sourceVid: "second-1", sourceSeriesID: "second", seasonNumber: 1, episodeNumber: 1, isWatched: true, watchedAt: thisMonth),
            EpisodeRecord(sourceVid: "third-1", sourceSeriesID: "third", seasonNumber: 1, episodeNumber: 1, isWatched: true, watchedAt: lastMonth),
            EpisodeRecord(sourceVid: "untagged-1", sourceSeriesID: "untagged", seasonNumber: 1, episodeNumber: 1, isWatched: true, watchedAt: thisMonth),
            EpisodeRecord(sourceVid: "old-1", sourceSeriesID: "old", seasonNumber: 1, episodeNumber: 1, isWatched: true, watchedAt: lastMonth.addingTimeInterval(-366 * 86_400)),
            EpisodeRecord(sourceVid: "unwatched-1", sourceSeriesID: "second", seasonNumber: 1, episodeNumber: 3, isWatched: false, watchedAt: thisMonth)
        ]

        let summary = TagStatistics.summary(
            series: [first, second, third, untagged, old],
            episodes: episodes,
            period: .month,
            now: now,
            calendar: calendar
        )
        let proportions = Dictionary(uniqueKeysWithValues: summary.slices.map { ($0.tag, $0.proportion) })

        XCTAssertEqual(summary.workCount, 3)
        XCTAssertEqual(proportions["穿越"] ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(proportions["校园"] ?? 0, 1.0 / 6.0, accuracy: 0.0001)
        XCTAssertEqual(proportions["未分类"] ?? 0, 1.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(summary.slices.reduce(0) { $0 + $1.proportion }, 1, accuracy: 0.0001)

        let year = TagStatistics.summary(
            series: [first, second, third, untagged, old],
            episodes: episodes,
            period: .year(2026),
            now: now,
            calendar: calendar
        )
        let all = TagStatistics.summary(
            series: [first, second, third, untagged, old],
            episodes: episodes,
            period: .all,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(year.workCount, 4)
        XCTAssertEqual(all.workCount, 5)
    }

    func testTagStatisticsIncludesShelfWorksWithoutEpisodeProgress() {
        let first = SeriesRecord(sourceSeriesID: "first", title: "第一部", tagsText: "穿越,校园")
        let second = SeriesRecord(sourceSeriesID: "second", title: "第二部", tagsText: "穿越")

        let summary = TagStatistics.summary(series: [first, second], episodes: [], period: .all)
        let proportions = Dictionary(uniqueKeysWithValues: summary.slices.map { ($0.tag, $0.proportion) })

        XCTAssertEqual(summary.workCount, 2)
        XCTAssertEqual(proportions["穿越"] ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertEqual(proportions["校园"] ?? 0, 0.25, accuracy: 0.0001)
    }

    func testMonthlyTagStatisticsUsesViewingStatusChangeWhenEpisodesAreNotTracked() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 12))!
        let addedEarlier = calendar.date(from: DateComponents(year: 2025, month: 8, day: 10))!
        let startedThisMonth = calendar.date(from: DateComponents(year: 2026, month: 11, day: 9))!
        let series = SeriesRecord(
            sourceSeriesID: "series-1",
            title: "校园漫剧",
            tagsText: "校园,恋爱",
            createdAt: addedEarlier
        )
        let personal = PersonalRecord(sourceSeriesID: "series-1")
        personal.localShelfState = ShelfState.watching.rawValue
        personal.viewingStatusChangedAt = startedThisMonth

        let summary = TagStatistics.summary(
            series: [series],
            episodes: [],
            personalRecords: [personal],
            period: .month,
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(summary.workCount, 1)
        XCTAssertEqual(Set(summary.slices.map(\.tag)), Set(["校园", "恋爱"]))
    }

    func testMonthlyTagStatisticsUsesStatusChangeAlongsideOlderEpisodeHistory() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 12))!
        let oldEpisodeDate = calendar.date(from: DateComponents(year: 2025, month: 6, day: 10))!
        let statusChangeDate = calendar.date(from: DateComponents(year: 2026, month: 11, day: 9))!
        let series = SeriesRecord(
            sourceSeriesID: "series-1",
            title: "有旧进度的漫剧",
            tagsText: "都市,恋爱",
            createdAt: oldEpisodeDate
        )
        let episode = EpisodeRecord(
            sourceVid: "series-1#s1#e1",
            sourceSeriesID: "series-1",
            seasonNumber: 1,
            episodeNumber: 1,
            isWatched: true,
            watchedAt: oldEpisodeDate
        )
        let personal = PersonalRecord(sourceSeriesID: "series-1")
        personal.localShelfState = ShelfState.watching.rawValue
        personal.viewingStatusChangedAt = statusChangeDate

        let summary = TagStatistics.summary(
            series: [series],
            episodes: [episode],
            personalRecords: [personal],
            period: .month,
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(summary.workCount, 1)
        XCTAssertEqual(Set(summary.slices.map(\.tag)), Set(["都市", "恋爱"]))
    }

    func testBackgroundMetadataRefreshSchedulesAtNextFourAM() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let beforeDawn = calendar.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 3, minute: 30))!
        let afterDawn = calendar.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 4, minute: 30))!

        let sameDayRun = BackgroundMetadataRefresh.nextRun(after: beforeDawn, calendar: calendar)
        let nextDayRun = BackgroundMetadataRefresh.nextRun(after: afterDawn, calendar: calendar)

        XCTAssertEqual(calendar.component(.hour, from: sameDayRun), 4)
        XCTAssertEqual(calendar.component(.day, from: sameDayRun), 21)
        XCTAssertEqual(calendar.component(.hour, from: nextDayRun), 4)
        XCTAssertEqual(calendar.component(.day, from: nextDayRun), 22)
    }

    func testAppointmentRefreshRunsAfterExpiryAndThrottlesRepeatedForegroundChecks() {
        let appointmentDate = Date(timeIntervalSince1970: 1_800_000_000)
        let now = appointmentDate.addingTimeInterval(60 * 60)

        XCTAssertTrue(AppointmentRefreshGate.shouldRefresh(
            appointmentDate: appointmentDate,
            lastAttemptedAppointmentDate: nil,
            lastAttemptAt: nil,
            now: now
        ))
        XCTAssertFalse(AppointmentRefreshGate.shouldRefresh(
            appointmentDate: now.addingTimeInterval(60),
            lastAttemptedAppointmentDate: nil,
            lastAttemptAt: nil,
            now: now
        ))
        XCTAssertFalse(AppointmentRefreshGate.shouldRefresh(
            appointmentDate: appointmentDate,
            lastAttemptedAppointmentDate: appointmentDate,
            lastAttemptAt: now.addingTimeInterval(-23 * 60 * 60),
            now: now
        ))
        XCTAssertTrue(AppointmentRefreshGate.shouldRefresh(
            appointmentDate: appointmentDate,
            lastAttemptedAppointmentDate: appointmentDate,
            lastAttemptAt: now.addingTimeInterval(-25 * 60 * 60),
            now: now
        ))
    }

    func testTagStatisticsIncludesTwoHundredShelfWorksWithoutEpisodeProgress() {
        let records = (0..<200).map { index in
            SeriesRecord(
                sourceSeriesID: "series-\(index)",
                title: "作品 \(index)",
                tagsText: index.isMultiple(of: 2) ? "穿越,校园" : "都市,恋爱"
            )
        }
        let input = TagStatistics.input(series: records, episodes: [])
        let summary = TagStatistics.summary(input: input, period: .all)

        XCTAssertEqual(summary.workCount, 200)
        XCTAssertEqual(summary.slices.reduce(0) { $0 + $1.proportion }, 1, accuracy: 0.0001)
        XCTAssertEqual(Set(summary.slices.map(\.tag)), Set(["恋爱", "穿越", "都市", "校园"]))
    }

    func testYearlyTagStatisticsUsesSelectedCalendarYear() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 5))!
        let record = SeriesRecord(sourceSeriesID: "series-1", title: "测试作品", tagsText: "穿越")
        let episodes = [
            EpisodeRecord(
                sourceVid: "2025",
                sourceSeriesID: "series-1",
                seasonNumber: 1,
                episodeNumber: 1,
                isWatched: true,
                watchedAt: calendar.date(from: DateComponents(year: 2025, month: 6, day: 1))
            ),
            EpisodeRecord(
                sourceVid: "2024",
                sourceSeriesID: "series-1",
                seasonNumber: 1,
                episodeNumber: 2,
                isWatched: true,
                watchedAt: calendar.date(from: DateComponents(year: 2024, month: 6, day: 1))
            )
        ]

        let summary = TagStatistics.summary(
            series: [record],
            episodes: episodes,
            period: .year(2025),
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(summary.workCount, 1)
    }

    func testTagStatisticsYearOptionsIncludesViewingStatusChangeYear() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 21))!
        let oldCreationDate = calendar.date(from: DateComponents(year: 2024, month: 6, day: 1))!
        let statusChangeDate = calendar.date(from: DateComponents(year: 2025, month: 3, day: 1))!
        let series = SeriesRecord(
            sourceSeriesID: "series-1",
            title: "测试作品",
            tagsText: "都市",
            createdAt: oldCreationDate
        )
        let personal = PersonalRecord(sourceSeriesID: "series-1")
        personal.viewingStatusChangedAt = statusChangeDate
        let input = TagStatistics.input(series: [series], episodes: [], personalRecords: [personal])

        let years = TagStatistics.yearOptions(
            in: input,
            currentYear: calendar.component(.year, from: now),
            calendar: calendar
        )

        XCTAssertEqual(years, [2026, 2025, 2024])
    }

    func testMonthlyTagStatisticsUsesFollowDateInsteadOfReviewEditDateForLegacyWork() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 5))!
        let addedEarlier = calendar.date(from: DateComponents(year: 2025, month: 8, day: 10))!
        let followedThisMonth = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2))!
        let series = SeriesRecord(
            sourceSeriesID: "series-1",
            title: "测试作品",
            tagsText: "校园",
            createdAt: addedEarlier,
            updatedAt: now
        )
        let personal = PersonalRecord(sourceSeriesID: "series-1")
        personal.followedAt = followedThisMonth
        personal.updatedAt = addedEarlier

        let summary = TagStatistics.summary(
            series: [series],
            episodes: [],
            personalRecords: [personal],
            period: .month,
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(summary.workCount, 1)
        XCTAssertEqual(summary.slices.map(\.tag), ["校园"])
    }

    @MainActor
    func testNextSeasonDatePersistsOnPersonalRecord() throws {
        let schema = Schema([PersonalRecord.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let personal = PersonalRecord(sourceSeriesID: "series-1")
        personal.followsUpdates = true
        personal.nextSeasonDate = date
        context.insert(personal)
        try context.save()

        let loaded = try context.fetch(FetchDescriptor<PersonalRecord>()).first
        XCTAssertEqual(loaded?.nextSeasonDate, date)
    }

    func testCompletionStatusIsManualAndDefaultsToUnselected() {
        let record = SeriesRecord(sourceSeriesID: "series-1", title: "测试作品")

        XCTAssertEqual(
            SeriesCompletionStatus(rawValue: record.completionStatus ?? "") ?? .unknown,
            .unknown
        )

        record.completionStatus = SeriesCompletionStatus.completed.rawValue
        XCTAssertEqual(record.completionStatus, "completed")
        XCTAssertEqual(SeriesCompletionStatus.completed.title, "已完结")
    }

    func testSeasonChangeHistoryKeepsPreviousAndCurrentCounts() {
        let firstDate = Date(timeIntervalSince1970: 100)
        let secondDate = Date(timeIntervalSince1970: 200)
        let unchanged = OfficialSnapshot(sourceSeriesID: "unchanged", capturedAt: firstDate)
        unchanged.seasonCount = 1
        unchanged.episodeCount = 12

        let first = OfficialSnapshot(sourceSeriesID: "series-1", capturedAt: firstDate)
        first.seasonCount = 2
        first.episodeCount = 125
        let second = OfficialSnapshot(sourceSeriesID: "series-1", capturedAt: secondDate)
        second.seasonCount = 3
        second.episodeCount = 128

        let changes = SeasonChangeHistory.changes(from: [second, unchanged, first])
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes.first?.sourceSeriesID, "series-1")
        XCTAssertEqual(changes.first?.previousSeasonCount, 2)
        XCTAssertEqual(changes.first?.currentSeasonCount, 3)
        XCTAssertEqual(changes.first?.previousEpisodeCount, 125)
        XCTAssertEqual(changes.first?.currentEpisodeCount, 128)
        XCTAssertEqual(changes.first?.capturedAt, secondDate)
    }

    func testSeasonKeepsIndependentRatingAndReview() {
        let season = SeasonRecord(
            sourceSeriesID: "series-1",
            seasonNumber: 2,
            myRating: 4,
            review: "这一季节奏更紧。"
        )

        XCTAssertEqual(season.myRating, 4)
        XCTAssertEqual(season.review, "这一季节奏更紧。")
    }

    func testCoverSelectorPrefersCharacterPosterOverBanner() {
        let candidates = [
            CoverImageCandidate(
                url: "https://example.com/images/series-hero-banner.jpg",
                context: "<img class=\"hero-banner\" src=\"series-hero-banner.jpg\">"
            ),
            CoverImageCandidate(
                url: "https://example.com/images/main-character-poster.jpg",
                context: "<img class=\"poster cover\" alt=\"作品封面 主角\" src=\"main-character-poster.jpg\">"
            )
        ]

        XCTAssertEqual(
            CoverURLSelector.ranked(candidates).first?.url,
            "https://example.com/images/main-character-poster.jpg"
        )
    }

    func testCoverSelectorPrefersOfficialDetailPosterOverUIImages() {
        let title = "糯糯下山，师兄们都慌了第三季"
        let officialPoster = "https://p3-novel.byteimg.com/novel-pic/6fe7b369dfa0b42b98e254fa1d1e8e23~tplv-shrink:640:0.webp"
        let candidates = [
            CoverImageCandidate(
                url: "https://lf-dy-sourcecdn-tos.bytegecko.com/obj/lock.png",
                context: "<img class=\"m-lock\" src=\"lock.png\">"
            ),
            CoverImageCandidate(
                url: "https://p6-novel.byteimg.com/novel-pic/related.webp",
                context: "<img class=\"related-card\" src=\"related.webp\">"
            ),
            CoverImageCandidate(
                url: officialPoster,
                context: "<link rel=\"preload\" as=\"image\" href=\"\(officialPoster)\">"
            ),
            CoverImageCandidate(
                url: officialPoster,
                context: "<img class=\"image-main\" alt=\"\(title)\" fetchpriority=\"high\" src=\"\(officialPoster)\">"
            )
        ]

        XCTAssertEqual(
            CoverURLSelector.preferred(candidates, title: title)?.url,
            officialPoster
        )
    }

    func testCurrentSeriesCoverIsSelectedDirectlyBeforeGenericImageRanking() {
        let html = """
        <script>
        _ROUTER_DATA = {"loaderData":{"detail_page":{"seriesDetail":{"series_name":"当前作品第三季","series_cover":"https:\\u002F\\u002Fp3-novel.byteimg.com\\u002Fnovel-pic\\u002Fofficial-cover.image"}}}};
        </script>
        """

        XCTAssertEqual(
            HTMLMetadata.currentSeriesDetailCover(
                in: html,
                baseURL: URL(string: "https://hongguoduanju.com/detail")!
            )?.url,
            "https://p3-novel.byteimg.com/novel-pic/official-cover.image"
        )
    }

    func testOfficialDetailHTMLExtractsPreloadedAndStructuredPoster() {
        let title = "糯糯下山，师兄们都慌了第三季"
        let poster = "https://p3-novel.byteimg.com/novel-pic/poster.webp"
        let html = """
        <link rel="preload" as="image" href="\(poster)" type="image/webp">
        <script type="application/ld+json">
        {"@type":"TVSeries","name":"\(title)","image":"\(poster)"}
        </script>
        <img class="image-main" src="\(poster)" alt="\(title)" fetchpriority="high">
        <img class="m-lock" src="https://example.com/lock.png" alt="">
        """

        let candidates = HTMLMetadata.coverCandidates(
            in: html,
            baseURL: URL(string: "https://hongguoduanju.com/detail")!
        )

        XCTAssertEqual(
            CoverURLSelector.preferred(candidates, title: title)?.url,
            poster
        )
    }

    func testOfficialSeriesDetailCoverBeatsHeroAndRelatedWorkCovers() {
        let title = "当前作品第三季"
        let officialPoster = "https://p3-novel.byteimg.com/novel-pic/zzz-current.image"
        let html = """
        <link rel="preload" as="image" href="https://example.com/hero-background.jpg">
        <meta property="og:image" content="https://example.com/share-banner.jpg">
        <script>
        _ROUTER_DATA = {
          "loaderData": {
            "detail_page": {
              "videoList": [
                {"series_name":"相关作品","series_cover":"https://p3-novel.byteimg.com/novel-pic/aaa-related.image"}
              ],
              "seriesDetail": {
                "series_id":"current-series",
                "series_name":"\(title)",
                "series_cover":"\(officialPoster)"
              }
            }
          }
        };
        function runWindowFn() {}
        </script>
        """

        let candidates = HTMLMetadata.coverCandidates(
            in: html,
            baseURL: URL(string: "https://hongguoduanju.com/detail?series_id=current-series")!
        )

        XCTAssertEqual(
            CoverURLSelector.preferred(candidates, title: title)?.url,
            officialPoster
        )
    }

    func testOfficialDetailFixtureUsesCurrentSeriesCover() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sampleURL = projectRoot
            .appendingPathComponent("Tests")
            .appendingPathComponent("RedFruitTrackerTests")
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("hongguoduanju-series-detail.html")
        let html = try String(contentsOf: sampleURL, encoding: .utf8)
        let expected = "https://p3-novel.byteimg.com/novel-pic/6fe7b369dfa0b42b98e254fa1d1e8e23~tplv-shrink:640:0.image"
        let title = "糯糯下山，师兄们都慌了第三季"

        let candidates = HTMLMetadata.coverCandidates(
            in: html,
            baseURL: URL(string: "https://hongguoduanju.com/detail?series_id=7685224734895655960")!
        )

        XCTAssertEqual(
            CoverURLSelector.preferred(candidates, title: title)?.url,
            expected
        )
    }

    func testSharePageVideoIDBuildsOfficialDetailURL() throws {
        let html = #"<script>window.__DATA__={"video_id":"7675745080522574910"}</script>"#

        XCTAssertEqual(
            HTMLMetadata.officialDetailURL(in: html)?.absoluteString,
            "https://hongguoduanju.com/detail?series_id=7675745080522574910"
        )
    }

    func testSharePageNumericVideoIDBuildsOfficialDetailURL() throws {
        let html = #"<script>window.__DATA__={"video_id":7675745080522574910}</script>"#

        XCTAssertEqual(
            HTMLMetadata.officialDetailURL(in: html)?.absoluteString,
            "https://hongguoduanju.com/detail?series_id=7675745080522574910"
        )
    }

    func testClipboardShareDetectorOnlyAcceptsRedFruitLinks() {
        XCTAssertEqual(
            ClipboardShareDetector.redFruitURL(in: "分享给你 https://hongguoduanju.com/detail?series_id=123")?.host,
            "hongguoduanju.com"
        )
        XCTAssertEqual(
            ClipboardShareDetector.redFruitURL(in: "https://kylin.hainanyuyue.com/s/GXf3C13NXeQ/")?.host,
            "kylin.hainanyuyue.com"
        )
        XCTAssertNil(ClipboardShareDetector.redFruitURL(in: "https://example.com/detail?id=123"))
        XCTAssertNil(ClipboardShareDetector.redFruitURL(in: "https://hongguoduanju.com.attacker.invalid/detail?id=123"))
    }

    func testClipboardShareDetectorAcceptsTheCopiedRedFruitShareMessageAsIs() throws {
        let message = """
        漫剧《无敌帝夫，女帝的咸鱼丈夫他不装了》 - 免费好剧，尽在红果
        点击链接打开👉[https://novelquickapp.com/s/GGMIsH-oQUM/](https://novelquickapp.com/s/GGMIsH-oQUM/)
        复制本条消息后，打开「红果短剧App」后免费看全集~
        """

        let url = try XCTUnwrap(ClipboardShareDetector.redFruitURL(in: message))
        XCTAssertEqual(url.absoluteString, "https://novelquickapp.com/s/GGMIsH-oQUM/")
    }

    func testOfficialDetailFixtureExtractsSocialFieldsAndSeasonEpisodeTotals() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sampleURL = projectRoot
            .appendingPathComponent("Tests")
            .appendingPathComponent("RedFruitTrackerTests")
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("hongguoduanju-series-detail.html")
        let html = try String(contentsOf: sampleURL, encoding: .utf8)

        XCTAssertEqual(HTMLMetadata.currentSeriesSocialInfoDecimalValue(for: ["rating"], in: html), 9)
        XCTAssertEqual(HTMLMetadata.currentSeriesSocialInfoIntValue(for: ["rating_count"], in: html), 5611)
        XCTAssertEqual(
            HTMLMetadata.currentSeriesSocialInfoValue(for: ["text"], nestedKeys: ["hot_score_data"], in: html),
            "10116万热度"
        )

        let seasons = HTMLMetadata.seasons(
            in: html,
            baseURL: URL(string: "https://hongguoduanju.com/detail?series_id=7685224734895655960")!
        )
        XCTAssertEqual(seasons.map(\.seasonNumber), [2, 3])
        XCTAssertEqual(seasons.first(where: { $0.seasonNumber == 3 })?.episodeCount, 152)
        XCTAssertEqual(seasons.first(where: { $0.seasonNumber == 3 })?.episodes.count, 3)
        XCTAssertEqual(seasons.first(where: { $0.seasonNumber == 2 })?.episodeCount, 128)
    }

    func testOfficialDetailSeasonListKeepsSameTitleSeasonsWithoutGroupMetadata() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtureURL = projectRoot
            .appendingPathComponent("Tests")
            .appendingPathComponent("RedFruitTrackerTests")
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("hongguoduanju-series-detail.html")
        let html = try String(contentsOf: fixtureURL, encoding: .utf8)
        let seasons = HTMLMetadata.officialDetailSeasons(
            in: html,
            baseURL: URL(string: "https://hongguoduanju.com/detail?series_id=7685224734895655960")!
        )

        XCTAssertEqual(seasons.map(\.seasonNumber), [2, 3])
        XCTAssertEqual(seasons.map(\.episodeCount), [128, 152])
        XCTAssertTrue(seasons.allSatisfy(\.isOfficialSeason))
        XCTAssertEqual(
            seasons.compactMap(\.sourceURL).compactMap(URL.init(string:)).compactMap(HTMLMetadata.officialSeriesID(in:)),
            ["7685224734895655900", "7685224734895655960"]
        )
    }

    func testOfficialDetailSeasonListKeepsListedSeasonWithUnknownEpisodeCount() {
        let html = #"""
        <script>_ROUTER_DATA={"loaderData":{"detail_page":{"videoList":[{"series_id":"12345678901234567891","series_name":"测试作品第一季","episode_cnt":12},{"series_id":"12345678901234567892","series_name":"测试作品第二季"}],"seriesDetail":{"series_id":"12345678901234567891","series_name":"测试作品第一季","episode_cnt":12}}}};</script>
        """#
        let seasons = HTMLMetadata.officialDetailSeasons(
            in: html,
            baseURL: URL(string: "https://hongguoduanju.com/detail?series_id=12345678901234567891")!
        )

        XCTAssertEqual(seasons.map(\.seasonNumber), [1, 2])
        XCTAssertEqual(seasons.map(\.episodeCount), [12, 0])
        XCTAssertTrue(seasons.last?.isEpisodeCountEstimated == true)
        XCTAssertTrue(seasons.allSatisfy(\.isOfficialSeason))
    }

    @MainActor
    func testRelatedDramaPayloadExposesCrossTitleSeasonCandidatesForGroupVerification() async throws {
        let firstID = "7685679311990295614"
        let secondID = "7697838550804352025"
        let otherID = "12345678901234567893"
        let group = "7687578945746652184"
        let firstTitle = "相亲失败！我把精神小妹捧成天后"
        let secondTitle = "难掩喜欢！唱响闪耀星途第二季"
        func detail(id: String, title: String, episodes: Int, group: String, related: [(String, String)]) -> String {
            let rows = related.map { #"{"series_id":"\#($0.0)","series_name":"\#($0.1)"}"# }.joined(separator: ",")
            let args = #"["detail_page","recommendations",{"videoList":[],"relatedDramas":[\#(rows)]}]"#
                .replacingOccurrences(of: "\"", with: "&quot;")
            return #"""
            <script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"series_id":"\#(id)","series_name":"\#(title)","episode_cnt":\#(episodes),"season_info":{"series_group_id":"\#(group)"}}}}};</script>
            <script async data-fn-name="r" data-script-src="modern-run-router-data-fn" data-fn-args='\#(args)'></script>
            """#
        }
        func share(_ id: String) -> String {
            #"<script>_ROUTER_DATA={"loaderData":{"video-detail-share_page":{"pageData":{},"rpcRequestParams":{"series_id":"\#(id)"}}}};</script>"#
        }
        let firstURL = try XCTUnwrap(URL(string: "https://novelquickapp.com/s/PsrSLkzhJjI/"))
        let secondURL = try XCTUnwrap(URL(string: "https://novelquickapp.com/s/jtP8mwfTQQM/"))
        let pages = [
            firstURL: share(firstID), secondURL: share(secondID),
            HTMLMetadata.officialDetailURL(seriesID: firstID): detail(
                id: firstID, title: firstTitle, episodes: 127, group: group,
                related: [(secondID, secondTitle), (otherID, secondTitle)]
            ),
            HTMLMetadata.officialDetailURL(seriesID: secondID): detail(
                id: secondID, title: secondTitle, episodes: 112, group: group,
                related: [(firstID, firstTitle)]
            ),
            HTMLMetadata.officialDetailURL(seriesID: otherID): detail(
                id: otherID, title: secondTitle, episodes: 80, group: "9999999999999999999", related: []
            )
        ]
        let service = PublicMetadataService { url in
            if url.path == "/api/search/result" { throw PublicMetadataError.httpStatus(444) }
            guard let html = pages[url] else { throw PublicMetadataError.noMetadata }
            return html
        }
        let schema = Schema([SeriesRecord.self, SeasonRecord.self, EpisodeRecord.self, PersonalRecord.self,
                             OfficialSnapshot.self, UpdateNotificationRecord.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let existing = SeriesRecord(sourceSeriesID: "legacy-first", title: firstTitle, sourceURL: firstURL.absoluteString)
        let personal = PersonalRecord(sourceSeriesID: existing.sourceSeriesID)
        personal.myRating = 8.5
        personal.review = "已有评价"
        personal.nextSeasonDate = Date(timeIntervalSinceNow: -3600)
        context.insert(personal)
        context.insert(existing)
        context.insert(SeasonRecord(sourceSeriesID: existing.sourceSeriesID, seasonNumber: 1, episodeCount: 127))
        try context.save()
        for link in [firstURL, secondURL] {
            let metadata = try await service.fetch(from: link, refresh: link == secondURL)
            XCTAssertEqual(metadata.sourceGroupID, group)
            XCTAssertEqual(metadata.title, firstTitle)
            XCTAssertEqual(metadata.seasons.map(\.seasonNumber), [1, 2])
            XCTAssertEqual(metadata.seasons.map(\.episodeCount), [127, 112])
            XCTAssertEqual(metadata.confirmedSeasonNumbersByID, [firstID: 1, secondID: 2])
            let identity = SeriesImportIdentity(title: metadata.title, fallbackURL: link, sourceGroupID: metadata.sourceGroupID)
            XCTAssertTrue(try SeriesRecordLookup.existing(
                matching: identity, in: context, knownSeasonIDs: Set(metadata.confirmedSeasonNumbersByID.keys)
            ) === existing)
        }
        let incomplete = PublicMetadataService { url in
            if url.path == "/api/search/result" { throw PublicMetadataError.httpStatus(444) }
            if url == HTMLMetadata.officialDetailURL(seriesID: secondID) { throw PublicMetadataError.noMetadata }
            guard let html = pages[url] else { throw PublicMetadataError.noMetadata }
            return html.replacingOccurrences(of: #""episode_cnt":127"#, with: #""episode_cnt":127,"is_finished":true"#)
        }
        _ = try await MetadataRefreshService.refresh(existing, in: context, service: incomplete)
        XCTAssertNotNil(personal.nextSeasonDate)
        _ = try await MetadataRefreshService.refresh(existing, in: context, service: service)
        let stored = try context.fetch(FetchDescriptor<SeasonRecord>(sortBy: [SortDescriptor(\.seasonNumber)]))
        XCTAssertEqual(stored.map(\.seasonNumber), [1, 2])
        XCTAssertEqual(stored.map(\.episodeCount), [127, 112])
        XCTAssertEqual(Set(stored.map(\.sourceSeriesID)), [existing.sourceSeriesID])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<SeriesRecord>()), 1)
        XCTAssertNil(personal.nextSeasonDate)
        XCTAssertEqual(personal.myRating, 8.5)
        XCTAssertEqual(personal.review, "已有评价")
    }

    @MainActor
    func testPublicSeasonSearchFindsLaterSeasonsAfterHTTP444() async throws {
        let title = "九恶妃每日一问，陛下驾崩了吗？"
        let group = "7663690676885802009"
        let first = "7662285499981122585"
        let eighth = "7700504170154970174"
        let ninth = "7706563115583818777"
        let unrelated = "7706535329108347929"
        func detail(_ id: String, _ title: String, _ episodes: Int) -> String {
            #"<script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"series_id":"\#(id)","series_name":"\#(title)","episode_cnt":\#(episodes),"season_info":{"series_group_id":"\#(group)"}}}}};</script>"#
        }
        let pages = [
            first: detail(first, title, 72),
            eighth: detail(eighth, title + "第八季", 300),
            ninth: detail(ninth, title + "第九季", 190)
        ]
        let service = PublicMetadataService { url in
            if url.path == "/api/search/result" { throw PublicMetadataError.httpStatus(444) }
            if url.path.hasPrefix("/search/") {
                let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "page" })?.value
                if page == "2" {
                    return #"{"searchList":[{"video_data":{"series_id":"\#(ninth)","series_title":"\#(title)第九季"}}],"pageNum":2,"totalPages":2}"#
                }
                if url.path == "/search/" + title {
                    return #"{"searchList":[{"video_data":{"series_id":"\#(eighth)","series_title":"\#(title)第八季"}},{"video_data":{"series_id":"\#(unrelated)","series_title":"逐鸾第六季"}}],"pageNum":1,"totalPages":2}"#
                }
                return #"{"searchList":[],"pageNum":1,"totalPages":1}"#
            }
            guard let id = HTMLMetadata.officialSeriesID(in: url), let html = pages[id] else {
                throw PublicMetadataError.noMetadata
            }
            return html
        }
        let metadata = try await service.fetch(from: HTMLMetadata.officialDetailURL(seriesID: first), refresh: true)
        XCTAssertEqual(metadata.seasons.map(\.seasonNumber), [1, 8, 9])
        XCTAssertEqual(metadata.seasons.map(\.episodeCount), [72, 300, 190])
        XCTAssertEqual(metadata.confirmedSeasonNumbersByID, [first: 1, eighth: 8, ninth: 9])
        XCTAssertFalse(metadata.seasonRefreshIssues.contains { $0.contains("444") || $0.contains(unrelated) })
    }

    @MainActor
    func testOfficialSeasonDiscoveryDisplaysOneHundredVerifiedSeasons() async throws {
        let groupID = "7687578945746652184"
        let idPrefix: Int64 = 7_685_000_000_000_000_000
        let ids = Dictionary(uniqueKeysWithValues: (1...100).map { ($0, String(idPrefix + Int64($0))) })
        let recommendations = (2...100).map { number in
            ["series_id": ids[number]!, "series_name": "百季长剧第\(number)季"] as [String: Any]
        }
        var pages: [URL: String] = [:]
        for number in 1...100 {
            let seriesID = ids[number]!
            let detail: [String: Any] = [
                "series_id": seriesID,
                "series_name": "百季长剧第\(number)季",
                "episode_cnt": 10,
                "season_info": [
                    "series_group_id": groupID,
                    "season_number": number
                ]
            ]
            let routeData: [String: Any] = [
                "loaderData": [
                    "detail_page": ["seriesDetail": detail]
                ]
            ]
            let recommendationData: [String: Any] = [
                "videoList": [],
                "relatedDramas": number == 1 ? recommendations : []
            ]
            let arguments: [Any] = ["detail_page", "recommendations", recommendationData]
            let routeJSON = String(decoding: try JSONSerialization.data(withJSONObject: routeData), as: UTF8.self)
            let argumentJSON = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
                .replacingOccurrences(of: "\"", with: "&quot;")
            let html = """
            <script>_ROUTER_DATA=\(routeJSON);</script>
            <script data-fn-name="r" data-fn-args='\(argumentJSON)'></script>
            """
            pages[HTMLMetadata.officialDetailURL(seriesID: seriesID)] = html
        }
        let service = PublicMetadataService { url in
            if url.path == "/api/search/result" {
                return #"{"searchList":[],"pageNum":1,"totalPages":1,"hasMore":false}"#
            }
            guard let html = pages[url] else { throw PublicMetadataError.noMetadata }
            return html
        }

        let firstURL = HTMLMetadata.officialDetailURL(seriesID: ids[1]!)
        let metadata = try await service.fetch(from: firstURL)

        XCTAssertEqual(metadata.seasons.map(\.seasonNumber), Array(1...100))
        XCTAssertEqual(metadata.seasons.map(\.episodeCount), Array(repeating: 10, count: 100))
        XCTAssertEqual(metadata.confirmedSeasonNumbersByID.count, 100)
    }

    func testStructuredHeatAndRatingOutrankGenericOpenGraphValues() {
        let html = #"""
        <meta property="og:heat" content="4100万">
        <meta property="og:rating" content="6.0">
        <script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"popularity":41000000},"seriesSocialInfo":{"rating":"9.1","hot_score_data":{"text":"3600万热度","score":"3600万"}}}}};</script>
        """#

        XCTAssertEqual(HTMLMetadata.officialHeatText(in: html), "3600万热度")
        XCTAssertEqual(HTMLMetadata.officialHeatScore(in: html), 36_000_000)
        XCTAssertEqual(HTMLMetadata.officialRating(in: html), 9.1)

        let detailOnlyHeat = #"<script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"popularity":41000000}}}};</script>"#
        XCTAssertEqual(HTMLMetadata.officialHeatText(in: detailOnlyHeat), "4100万")
        XCTAssertEqual(HTMLMetadata.officialHeatScore(in: detailOnlyHeat), 41_000_000)
    }

    func testSharedManjuHeatOutranksDifferentDetailPlatformHeat() {
        let sharePage = #"<script>_ROUTER_DATA={"loaderData":{"video-animation-share_page":{"pageData":{"series_data":{"popularity":36000000}}}}};</script>"#
        let detailPage = #"<script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"popularity":41000000}}}};</script>"#

        XCTAssertEqual(HTMLMetadata.officialHeatText(in: sharePage, fallbackHTML: detailPage), "3600万")
        XCTAssertEqual(HTMLMetadata.officialHeatScore(in: sharePage, fallbackHTML: detailPage), 36_000_000)
    }

    func testSeasonParserReadsSnakeCaseSeasonListAndEpisodeIndexes() {
        let html = #"""
        <script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"series_name":"星海纪元第三季","episode_cnt":2,"video_data":{"video_list":[{"vid":"s3e2","vid_index":2,"title":"第2集"},{"vid":"s3e1","vid_index":1,"title":"第1集"}]}},"video_list":[{"series_name":"星海纪元第一季","series_id":"s1","episode_cnt":90},{"series_name":"星海纪元第二季","series_id":"s2","episode_cnt":80},{"series_name":"星海纪元第三季","series_id":"s3","episode_cnt":2}]}}};</script>
        """#
        let seasons = HTMLMetadata.seasons(
            in: html,
            baseURL: URL(string: "https://hongguoduanju.com/detail?series_id=s3")!
        )

        XCTAssertEqual(seasons.map(\.seasonNumber), [1, 2, 3])
        XCTAssertEqual(seasons.map(\.episodeCount), [90, 80, 2])
        XCTAssertEqual(seasons.last?.episodes.map(\.sourceVid), ["s3e1", "s3e2"])
        XCTAssertEqual(seasons.last?.episodes.map(\.episodeNumber), [1, 2])
    }

    func testSeasonMetadataMergeKeepsOtherSeasonsAndPrefersCurrentDetailCount() {
        let detail = [PublicSeasonMetadata(
            seasonNumber: 3,
            title: "第三季",
            episodeCount: 152,
            sourceURL: "https://example.com/detail?s=3",
            episodes: []
        )]
        let share = [
            PublicSeasonMetadata(seasonNumber: 2, title: "第二季", episodeCount: 128, sourceURL: nil, episodes: []),
            PublicSeasonMetadata(seasonNumber: 3, title: "第三季", episodeCount: 150, sourceURL: nil, episodes: [])
        ]

        let merged = PublicSeasonMetadataMerger.merge(primary: detail, supplement: share)

        XCTAssertEqual(merged.map(\.seasonNumber), [2, 3])
        XCTAssertEqual(merged.map(\.episodeCount), [128, 152])
        XCTAssertEqual(merged.last?.sourceURL, "https://example.com/detail?s=3")
    }

    func testSeasonListedOnCurrentDetailPageSurvivesMissingGroupIDOnItsDetailPage() {
        XCTAssertTrue(OfficialSeasonGroupVerification.accepts(
            expectedGroupID: "same-series-group",
            candidateGroupID: nil,
            listedSeasonNumber: 4,
            candidateSeasonNumber: 4,
            expectedBaseTitle: "测试漫剧",
            candidateBaseTitle: "测试漫剧"
        ))
        XCTAssertFalse(OfficialSeasonGroupVerification.accepts(
            expectedGroupID: "same-series-group",
            candidateGroupID: nil,
            listedSeasonNumber: nil,
            candidateSeasonNumber: 4,
            expectedBaseTitle: "测试漫剧",
            candidateBaseTitle: nil
        ))
        XCTAssertFalse(OfficialSeasonGroupVerification.accepts(
            expectedGroupID: "same-series-group",
            candidateGroupID: nil,
            listedSeasonNumber: 3,
            candidateSeasonNumber: 4,
            expectedBaseTitle: "测试漫剧",
            candidateBaseTitle: "测试漫剧"
        ))
        XCTAssertTrue(OfficialSeasonGroupVerification.accepts(
            expectedGroupID: "same-series-group",
            candidateGroupID: nil,
            listedSeasonNumber: nil,
            candidateSeasonNumber: 4,
            expectedBaseTitle: "测试漫剧",
            candidateBaseTitle: "测试漫剧第四季"
        ))
        XCTAssertFalse(OfficialSeasonGroupVerification.accepts(
            expectedGroupID: "same-series-group",
            candidateGroupID: nil,
            listedSeasonNumber: nil,
            candidateSeasonNumber: 4,
            expectedBaseTitle: "测试漫剧",
            candidateBaseTitle: "测试漫剧番外"
        ))
        XCTAssertFalse(OfficialSeasonGroupVerification.accepts(
            expectedGroupID: "same-series-group",
            candidateGroupID: "another-series-group",
            listedSeasonNumber: 4,
            candidateSeasonNumber: 4,
            expectedBaseTitle: "测试漫剧",
            candidateBaseTitle: "测试漫剧"
        ))
    }

    func testRedFruitManjuShareFixtureUsesCurrentSeriesMetadataOnly() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sampleURL = projectRoot
            .appendingPathComponent("Tests")
            .appendingPathComponent("RedFruitTrackerTests")
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("redfruit-manju-share.html")
        let html = try String(contentsOf: sampleURL, encoding: .utf8)
        let baseURL = URL(string: "https://kylin.hainanyuyue.com/s/Km7WJeQrFIE/")!

        XCTAssertEqual(
            HTMLMetadata.currentSeriesDetailValue(for: ["title"], in: html),
            "红袖伴我，修清玄第一季"
        )
        XCTAssertEqual(
            HTMLMetadata.currentSeriesDetailCover(in: html, baseURL: baseURL)?.url,
            "https://p6-novel.byteimg.com/novel-pic/current-series-cover.image"
        )
        XCTAssertEqual(
            HTMLMetadata.currentSeriesDetailDecimalValue(for: ["popularity"], in: html),
            38_927_338
        )
        XCTAssertEqual(
            HTMLMetadata.currentSeriesDetailCompactCountText(for: ["popularity"], in: html),
            "3892.7万"
        )
        XCTAssertEqual(HTMLMetadata.officialHeatText(in: html), "3892.7万")
        XCTAssertEqual(HTMLMetadata.officialHeatScore(in: html), 38_927_338)
        XCTAssertNil(
            HTMLMetadata.selectedCoverURL(in: html, baseURL: baseURL, title: "红袖伴我，修清玄第一季")
        )
        XCTAssertEqual(
            HTMLMetadata.currentSeriesDetailValue(for: ["category_list"], in: html),
            "玄幻,穿越,系统,修真,异界"
        )
        XCTAssertNil(HTMLMetadata.currentSeriesSocialInfoDecimalValue(for: ["rating"], in: html))

        let seasons = HTMLMetadata.seasons(in: html, baseURL: baseURL)
        XCTAssertEqual(seasons.map(\.seasonNumber), [1])
        XCTAssertEqual(seasons.first?.episodeCount, 245)
        XCTAssertEqual(seasons.first?.episodes.count, 12)
        XCTAssertEqual(seasons.first?.episodes.last?.sourceVid, "chapter-12")
    }

    func testManjuSharePageDoesNotUseGenericImageWhenOfficialCoverIsMissing() {
        let html = #"""
        <meta property="og:image" content="https://example.com/video-first-frame.jpg">
        <script>
        _ROUTER_DATA = {"loaderData":{"video-animation-share_page":{"pageData":{"series_data":{"title":"测试作品"}}}}};
        </script>
        """#
        let baseURL = URL(string: "https://kylin.hainanyuyue.com/s/example/")!

        XCTAssertNil(HTMLMetadata.selectedCoverURL(in: html, baseURL: baseURL, title: "测试作品"))
        XCTAssertTrue(HTMLMetadata.coverCandidates(in: html, baseURL: baseURL).isEmpty)
    }

    func testManjuSharePageDoesNotUseLandscapeVideoFrameAsCover() {
        let html = #"""
        <script>
        window._ROUTER_DATA = {
          "loaderData": {
            "video-animation-share_page": {
              "pageData": {
                "series_data": {
                  "title": "横向视频作品",
                  "series_cover": "https:\u002F\u002Fexample.com\u002Fseries-cover.jpg",
                  "video_meta": {"width": 640, "height": 360}
                }
              }
            }
          }
        };
        </script>
        """#
        let baseURL = URL(string: "https://kylin.hainanyuyue.com/s/landscape/")!

        XCTAssertNil(
            HTMLMetadata.selectedCoverURL(
                in: html,
                baseURL: baseURL,
                title: "横向视频作品"
            )
        )
    }

    func testManjuSharePagePrefersDistinctFallbackPosterOverLandscapeVideoFrame() {
        let html = #"""
        <meta property="og:image" content="https://example.com/series-cover.jpg">
        <script>
        window._ROUTER_DATA = {
          "loaderData": {
            "video-animation-share_page": {
              "pageData": {
                "series_data": {
                  "title": "带备用海报的作品",
                  "series_cover": "https:\u002F\u002Fexample.com\u002Fseries-cover.jpg",
                  "series_cover_fallback": ["https:\u002F\u002Fexample.com\u002Fcharacter-poster.jpg"],
                  "video_meta": {"width": 640, "height": 360}
                }
              }
            }
          }
        };
        </script>
        """#
        let baseURL = URL(string: "https://kylin.hainanyuyue.com/s/fallback/")!

        XCTAssertEqual(
            HTMLMetadata.selectedCoverURL(
                in: html,
                baseURL: baseURL,
                title: "带备用海报的作品"
            ),
            "https://example.com/character-poster.jpg"
        )
    }

    func testSSRCurrentSeriesMetadataExposesOfficialFields() {
        let html = #"""
        <script>
        _ROUTER_DATA = {
          "loaderData": {
            "detail_page": {
              "seriesDetail": {
                "series_name": "测试作品",
                "series_intro": "这是公开简介。",
                "score": 8.8,
                "heat": "3930万",
                "tags": ["修仙", "爽剧"]
              }
            }
          }
        };
        </script>
        """#

        XCTAssertEqual(HTMLMetadata.currentSeriesDetailValue(for: ["series_intro"], in: html), "这是公开简介。")
        XCTAssertEqual(HTMLMetadata.currentSeriesDetailDecimalValue(for: ["score"], in: html), 8.8)
        XCTAssertEqual(HTMLMetadata.currentSeriesDetailValue(for: ["heat"], in: html), "3930万")
        XCTAssertEqual(HTMLMetadata.currentSeriesDetailValue(for: ["tags"], in: html), "修仙,爽剧")
    }

    func testOriginalNovelMetadataReadsOpenGraphAndNestedBookInfo() {
        let html = #"""
        <meta property="og:novel:book_name" content="一纸婚书">
        <meta property="og:novel:read_url" content="/book/one-paper">
        <meta property="og:novel:image" content="/images/one-paper.jpg">
        <meta property="og:novel:rating" content="8.7">
        <meta property="og:novel:status" content="连载中">
        <script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"bookInfo":{"bookName":"JSON书名"}}}}};</script>
        """#
        let baseURL = URL(string: "https://hongguoduanju.com/detail")!

        XCTAssertEqual(HTMLMetadata.originalTitle(in: html), "JSON书名")
        XCTAssertEqual(HTMLMetadata.originalURL(in: html, baseURL: baseURL), "https://hongguoduanju.com/book/one-paper")
        XCTAssertEqual(HTMLMetadata.originalCoverURL(in: html, baseURL: baseURL), "https://hongguoduanju.com/images/one-paper.jpg")
        XCTAssertEqual(HTMLMetadata.originalRating(in: html), 8.7)
        XCTAssertEqual(HTMLMetadata.originalStatus(in: html), "连载中")
    }

    func testCoverSelectorDoesNotAutoSelectLowConfidenceUIImage() {
        let candidates = [
            CoverImageCandidate(
                url: "https://example.com/lock.png",
                context: "<img class=\"m-lock\" src=\"lock.png\">"
            ),
            CoverImageCandidate(
                url: "https://example.com/loading.png",
                context: "<img class=\"loading\" src=\"loading.png\">"
            )
        ]

        XCTAssertNil(CoverURLSelector.preferred(candidates, title: "测试漫剧"))
    }

    func testCoverReplacementOnlyTargetsLikelyVideoFrames() {
        XCTAssertTrue(CoverURLSelector.shouldReplaceExisting(nil))
        XCTAssertTrue(CoverURLSelector.shouldReplaceExisting("https://example.com/video-first-frame.jpg"))
        XCTAssertTrue(CoverURLSelector.shouldReplaceExisting("https://example.com/share-cover.jpg"))
        XCTAssertFalse(CoverURLSelector.shouldReplaceExisting("https://example.com/character-poster.jpg"))
    }

    func testCoverSelectorDeduplicatesURLs() {
        let candidates = [
            CoverImageCandidate(
                url: "https://example.com/cover.jpg",
                context: "<meta property=\"og:image\" content=\"cover.jpg\">"
            ),
            CoverImageCandidate(
                url: "https://example.com/cover.jpg",
                context: "<img class=\"cover\" src=\"cover.jpg\">"
            )
        ]

        XCTAssertEqual(CoverURLSelector.ranked(candidates).map(\.url), ["https://example.com/cover.jpg"])
    }

    func testCoverSelectorDeduplicatesByteimgCDNAndResizeVariants() {
        let canonicalPoster = CoverImageCandidate(
            url: "https://p3-novel.byteimg.com/novel-pic/poster-123~tplv-shrink:640:0.image",
            context: "official-current-series-cover"
        )
        let resizedPoster = CoverImageCandidate(
            url: "https://p6-novel.byteimg.com/novel-pic/poster-123~tplv-shrink:1080:0.webp?token=cache",
            context: "og:image"
        )

        let ranked = CoverURLSelector.ranked([resizedPoster, canonicalPoster])

        XCTAssertEqual(ranked.map(\.url), [canonicalPoster.url])
    }

    func testCoverSelectorCanonicalizesCommonCDNResizeParameters() {
        let resized = CoverImageCandidate(
            url: "https://images.example/poster.jpg?width=320&quality=70&token=one",
            context: "poster"
        )
        let alternate = CoverImageCandidate(
            url: "http://images.example/poster.webp?height=640&fm=webp&token=two",
            context: "poster"
        )

        XCTAssertEqual(CoverURLSelector.ranked([resized, alternate]).count, 1)
    }

    func testCoverCandidateDeduplicatorDropsDifferentURLsWithMatchingImageFingerprints() {
        let first = VerifiedCoverCandidate(
            candidate: CoverImageCandidate(url: "https://cdn-a.example/poster.jpg", context: "official poster"),
            width: 400,
            height: 600,
            fingerprint: 0xAA55AA55AA55AA55
        )
        let resizedCopy = VerifiedCoverCandidate(
            candidate: CoverImageCandidate(url: "https://cdn-b.example/poster.webp", context: "image"),
            width: 240,
            height: 360,
            fingerprint: 0xAA55AA55AA55AA5D
        )
        let landscape = VerifiedCoverCandidate(
            candidate: CoverImageCandidate(url: "https://cdn-c.example/video.jpg", context: "video"),
            width: 600,
            height: 400,
            fingerprint: 0x1122334455667788
        )

        let unique = CoverCandidateDeduplicator.uniquePortraits([first, resizedCopy, landscape])

        XCTAssertEqual(unique.map(\.candidate.url), [first.candidate.url])
    }

    func testCoverImageFingerprintGroupsSimilarGrayscaleImages() throws {
        var original = (0..<64).map { index in UInt8((index % 8) * 28) }
        var resizedVariant = original
        resizedVariant[0] = min(255, resizedVariant[0] + 12)
        resizedVariant[1] = min(255, resizedVariant[1] + 12)

        let firstHash = try XCTUnwrap(CoverImageFingerprint.hash(grayscaleSamples: original))
        let resizedHash = try XCTUnwrap(CoverImageFingerprint.hash(grayscaleSamples: resizedVariant))

        XCTAssertTrue(CoverImageFingerprint.isDuplicate(firstHash, resizedHash))
        original[63] = 255
        XCTAssertNotNil(CoverImageFingerprint.hash(grayscaleSamples: original))
    }

    func testSeriesKeepsOriginalShareURLInsteadOfSeasonDetailURL() {
        let originalShareURL = "https://share.example.com/work/abc"
        let resolvedSeasonURL = "https://hongguoduanju.com/detail?series_id=season-1"

        XCTAssertEqual(
            SeriesLinkPolicy.primary(existing: originalShareURL, incoming: resolvedSeasonURL),
            originalShareURL
        )
        XCTAssertEqual(
            SeriesLinkPolicy.primary(existing: nil, incoming: originalShareURL),
            originalShareURL
        )
        XCTAssertEqual(
            SeriesLinkPolicy.primary(existing: resolvedSeasonURL, incoming: originalShareURL),
            originalShareURL
        )
    }

    func testSharePayloadParserAcceptsURLTextAndData() {
        let expected = URL(string: "https://example.com/series/123")!

        XCTAssertEqual(SharePayloadParser.url(from: expected), expected)
        XCTAssertEqual(SharePayloadParser.url(from: "分享链接：\(expected.absoluteString)"), expected)
        XCTAssertEqual(SharePayloadParser.url(from: Data(expected.absoluteString.utf8)), expected)
    }

    func testShareInboxQueuesSharedURLWithoutCopyingAndDeduplicatesRepeatedShares() throws {
        let suiteName = "ShareInboxTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let sharedURL = URL(string: "https://example.com/series/123")!

        XCTAssertTrue(ShareInbox.enqueue(sharedURL, in: defaults))
        XCTAssertTrue(ShareInbox.enqueue(sharedURL, in: defaults))

        XCTAssertEqual(ShareInbox.pendingURLs(in: defaults), [sharedURL])
        ShareInbox.remove(sharedURL, in: defaults)
        XCTAssertTrue(ShareInbox.pendingURLs(in: defaults).isEmpty)
    }

    func testShareCallbackCarriesOriginalURLToHostApp() throws {
        let sharedURL = URL(string: "https://hongguoduanju.com/detail?series_id=123")!
        let callback = try XCTUnwrap(ShareRoute.callbackURL(for: sharedURL))
        XCTAssertEqual(ShareRoute.sharedURL(from: callback), sharedURL)
    }

    func testShareRouteCarriesAndRecoversTheSharedURL() throws {
        let sharedURL = URL(string: "https://example.com/series/123?from=share")!
        let callback = try XCTUnwrap(ShareRoute.callbackURL(for: sharedURL))

        XCTAssertEqual(ShareRoute.sharedURL(from: callback), sharedURL)
    }

    func testCompletionStatusRecognizesBooleanAndChineseText() {
        let completed = #"<script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"is_finished":true}}}};</script>"#
        let ongoing = #"<script>_ROUTER_DATA={"loaderData":{"detail_page":{"seriesDetail":{"status":"连载中"}}}};</script>"#

        XCTAssertEqual(HTMLMetadata.completionStatus(in: completed), SeriesCompletionStatus.completed.rawValue)
        XCTAssertEqual(HTMLMetadata.completionStatus(in: ongoing), SeriesCompletionStatus.ongoing.rawValue)
    }

    func testHeatTrendAggregationBuildsDailySamplesAndObservedRange() throws {
        let calendar = Calendar(identifier: .gregorian)
        let firstDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 9)))
        let secondDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 18)))
        let first = OfficialSnapshot(sourceSeriesID: "series", capturedAt: firstDate)
        first.officialHeatScore = 30
        let second = OfficialSnapshot(sourceSeriesID: "series", capturedAt: secondDate)
        second.officialHeatScore = 42

        let samples = HeatTrendAggregation.samples(
            from: [second, first],
            granularity: .day,
            value: { $0.officialHeatScore },
            calendar: calendar
        )

        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(samples.first?.value, 42)
        XCTAssertEqual(samples.first?.highestObserved, 42)
        XCTAssertEqual(samples.first?.lowestObserved, 30)
        XCTAssertEqual(samples.first?.observationCount, 2)
    }

    func testHeatTrendDateLabelsSharePointCoordinatesWithoutClippingAtEdges() throws {
        let size = CGSize(width: 320, height: 210)
        let rect = HeatTrendChartGeometry.plotRect(in: size)
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let last = first.addingTimeInterval(6 * 86_400)

        let firstPointX = HeatTrendChartGeometry.xPosition(for: first, first: first, last: last, in: rect)
        let firstLabelX = HeatTrendChartGeometry.xPosition(for: first, first: first, last: last, in: rect)
        let lastPointX = HeatTrendChartGeometry.xPosition(for: last, first: first, last: last, in: rect)
        let lastLabelX = HeatTrendChartGeometry.xPosition(for: last, first: first, last: last, in: rect)

        XCTAssertEqual(firstLabelX, firstPointX)
        XCTAssertEqual(lastLabelX, lastPointX)
        XCTAssertGreaterThanOrEqual(firstLabelX - 36, 0)
        XCTAssertLessThanOrEqual(lastLabelX + 36, size.width)
    }

    func testOfficialRatingWithoutHeatDoesNotCreateAHeatTrendPoint() {
        let snapshot = OfficialSnapshot(sourceSeriesID: "series")
        snapshot.officialRating = 9.2

        let samples = HeatTrendAggregation.samples(
            from: [snapshot],
            granularity: .day,
            value: { $0.officialHeatScore }
        )

        XCTAssertTrue(samples.isEmpty)
    }

    private func manjuShareFixture(
        title: String,
        episodeCount: Int,
        popularity: String,
        tags: String
    ) -> String {
        let tagValues = tags.split(separator: ",").map { "\"\($0)\"" }.joined(separator: ",")
        return #"""
        <script>
        window._ROUTER_DATA = {"loaderData":{"video-animation-share_page":{"pageData":{"series_data":{"title":"\#(title)","series_cover":"https:\u002F\u002Fp3-novel.byteimg.com\u002Fnovel-pic\u002Fcover.image","popularity":\#(popularity),"serial_count":\#(episodeCount),"category_list":[\#(tagValues)]},"chapter_ids":["chapter-1","chapter-2"]}}}}};
        </script>
        """#
    }
}
