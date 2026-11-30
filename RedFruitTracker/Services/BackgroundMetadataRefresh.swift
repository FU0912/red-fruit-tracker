import BackgroundTasks
import Foundation
import Observation
import SwiftData
import UIKit

@MainActor
@Observable
final class BackgroundMetadataRefresh {
    static let shared = BackgroundMetadataRefresh()
    private nonisolated static let taskIdentifier = "com.f.redfruittracker.metadata-refresh"
    private nonisolated static let continuedTaskPrefix = "com.f.redfruittracker.metadata-refresh-live"
    private static let batchKey = "redFruitTracker.metadataRefreshBatch"
    private static let cursorKey = "redFruitTracker.backgroundRefreshCursor"
    private static let statusKey = "redFruitTracker.backgroundRefreshProgress"
    private static let title = "更新漫剧资料"

    private struct Batch: Codable {
        let ids: [String]
        let skipped: Int
        var progress: BatchRefreshProgress

        init(ids: [String], skipped: Int) {
            self.ids = ids
            self.skipped = skipped
            progress = BatchRefreshProgress(total: ids.count)
        }
    }

    private(set) var progress = BatchRefreshProgress(total: 0)
    private(set) var isRunning = false
    private(set) var isStopping = false
    private(set) var status = UserDefaults.standard.string(forKey: BackgroundMetadataRefresh.statusKey) ?? ""

    @ObservationIgnored private var batch: Batch? {
        didSet {
            let data = batch.flatMap { try? JSONEncoder().encode($0) }
            UserDefaults.standard.set(data, forKey: Self.batchKey)
        }
    }

    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var pendingRequest: String?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.batchKey),
           let batch = try? JSONDecoder().decode(Batch.self, from: data),
           batch.progress.total == batch.ids.count,
           batch.progress.completed >= 0, batch.progress.completed <= batch.ids.count {
            self.batch = batch
            progress = batch.progress
            setStatus("更新待续 · \(progress.completed)/\(progress.total) 部")
        }
    }

    static func register(container: ModelContainer) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            Task { @MainActor in
                guard let task = task as? BGProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                shared.runScheduled(task, context: container.mainContext)
            }
        }
        shared.scheduleNextRun()
    }

    nonisolated static func nextRun(after now: Date, calendar: Calendar) -> Date {
        calendar.nextDate(
            after: now,
            matching: DateComponents(hour: 4, minute: 0),
            matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(24 * 60 * 60)
    }

    func start(in context: ModelContext) {
        guard !isRunning else { return }
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-refresh") {
            isRunning = true
            isStopping = false
            progress = BatchRefreshProgress(total: 1)
            operation = Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                resetRunState()
            }
            return
        }

        do {
            if batch == nil {
                batch = try makeBatch(in: context, scheduled: false)
                guard let batch else { return }
                progress = batch.progress
            }
        } catch {
            setStatus("准备更新失败：\(error.localizedDescription)")
            return
        }

        isRunning = true
        setStatus("正在启动更新")
        if #available(iOS 26, *), submitContinuedTask(in: context) { return }
        runWithShortBackgroundTime(in: context)
    }

    func resumeIfPending(in context: ModelContext) {
        guard batch != nil, !isRunning,
              UIApplication.shared.applicationState == .active,
              !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        isRunning = true
        runWithShortBackgroundTime(in: context)
    }

    func stop() {
        guard isRunning else { return }
        isStopping = true
        batch = nil
        if let pendingRequest {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: pendingRequest)
            resetRunState()
            setStatus("已停止更新 · \(progress.completed)/\(progress.total) 部")
            scheduleNextRun()
        } else {
            operation?.cancel()
        }
    }

    @available(iOS 26, *)
    private func submitContinuedTask(in context: ModelContext) -> Bool {
        let identifier = "\(Self.continuedTaskPrefix).\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            Task { @MainActor in
                guard let task = task as? BGContinuedProcessingTask, self.pendingRequest == identifier else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.pendingRequest = nil
                task.progress.totalUnitCount = Int64(self.progress.total)
                task.progress.completedUnitCount = Int64(self.progress.completed)
                self.run(in: context, onProgress: { progress in
                    task.progress.completedUnitCount = Int64(progress.completed)
                    task.updateTitle(Self.title, subtitle: "已处理 \(progress.completed)/\(progress.total) 部")
                }, onFinish: { success in
                    task.setTaskCompleted(success: success)
                }, onStart: { operation in
                    task.expirationHandler = {
                        operation.cancel()
                    }
                })
            }
        }
        guard registered else { return false }

        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier, title: Self.title, subtitle: "正在准备更新"
        )
        request.strategy = .fail
        pendingRequest = identifier
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            pendingRequest = nil
            return false
        }
    }

    private func runWithShortBackgroundTime(in context: ModelContext) {
        var assertion = UIBackgroundTaskIdentifier.invalid
        let endAssertion = {
            if assertion != .invalid {
                UIApplication.shared.endBackgroundTask(assertion)
                assertion = .invalid
            }
        }
        run(in: context, onFinish: { _ in
            endAssertion()
        }, onStart: { work in
            assertion = UIApplication.shared.beginBackgroundTask(withName: "RedFruitTracker.MetadataRefresh") {
                work.cancel()
                endAssertion()
            }
        })
        scheduleNextRun()
    }

    private func runScheduled(_ task: BGProcessingTask, context: ModelContext) {
        guard !isRunning else {
            task.setTaskCompleted(success: true)
            return
        }
        do {
            if batch == nil {
                batch = try makeBatch(in: context, scheduled: true)
            }
        } catch {
            setStatus("准备更新失败：\(error.localizedDescription)")
            task.setTaskCompleted(success: false)
            scheduleNextRun()
            return
        }

        guard let batch else {
            task.setTaskCompleted(success: true)
            scheduleNextRun()
            return
        }
        progress = batch.progress
        isRunning = true
        run(in: context, onFinish: { success in
            task.setTaskCompleted(success: success)
        }, onStart: { operation in
            task.expirationHandler = { operation.cancel() }
        })
    }

    private func run(
        in context: ModelContext,
        onProgress: ((BatchRefreshProgress) -> Void)? = nil,
        onFinish: @escaping (Bool) -> Void,
        onStart: ((Task<Void, Never>) -> Void)? = nil
    ) {
        let work = Task { @MainActor in
            var success = false
            var failure: String?
            do {
                success = try await processBatch(in: context, onProgress: onProgress)
            } catch is CancellationError {
                // Each completed record was saved before the batch checkpoint.
            } catch {
                failure = error.localizedDescription
            }

            if let failure {
                setStatus("更新已暂停 · \(failure)")
            } else if batch != nil {
                setStatus("更新待续 · \(progress.completed)/\(progress.total) 部")
            } else if !success {
                setStatus("已停止更新 · \(progress.completed)/\(progress.total) 部")
            }
            resetRunState()
            scheduleNextRun()
            onFinish(success)
        }
        operation = work
        onStart?(work)
    }

    private func processBatch(in context: ModelContext, onProgress: ((BatchRefreshProgress) -> Void)?) async throws -> Bool {
        guard let current = batch else { return false }
        let series = try context.fetch(FetchDescriptor<SeriesRecord>())
        let byID = Dictionary(series.map { ($0.sourceSeriesID, $0) }, uniquingKeysWith: { first, _ in first })
        for id in current.ids.dropFirst(current.progress.completed) {
            try Task.checkCancellation()
            guard var checkpoint = batch else { return false }
            var updated = false
            if let record = byID[id], !record.isDeleted {
                do {
                    switch try await MetadataRefreshService.refresh(record, in: context) {
                    case .updated: updated = true
                    case .alreadyRunning, .removed: break
                    }
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                }
            }
            guard batch != nil else { return false }

            checkpoint.progress.record(success: updated)
            progress = checkpoint.progress
            batch = checkpoint
            onProgress?(progress)
        }

        batch = nil
        UserDefaults.standard.removeObject(forKey: Self.cursorKey)
        let skipped = current.skipped > 0 ? " · 跳过无链接 \(current.skipped) 部" : ""
        setStatus("更新完成 · 成功 \(progress.succeeded) 部 · 失败 \(progress.failed) 部" + skipped)
        RecentSeriesWidgetSnapshot.refresh(context: context)
        return true
    }

    private func makeBatch(in context: ModelContext, scheduled: Bool) throws -> Batch? {
        let series = try context.fetch(FetchDescriptor<SeriesRecord>(sortBy: [
            SortDescriptor(\SeriesRecord.createdAt, order: scheduled ? .forward : .reverse),
            SortDescriptor(\SeriesRecord.sourceSeriesID)
        ]))
        var ids = series.compactMap { item -> String? in
            guard let address = item.sourceURL, let url = URL(string: address),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return item.sourceSeriesID
        }
        guard !ids.isEmpty else {
            setStatus("没有带网页链接的作品可更新")
            return nil
        }
        // Resume the interrupted sweep once for databases from builds using the old cursor.
        if scheduled, let cursor = UserDefaults.standard.string(forKey: Self.cursorKey),
           let index = ids.firstIndex(of: cursor) {
            ids = Array(ids.dropFirst(index + 1)) + Array(ids.prefix(index + 1))
        }
        return Batch(ids: ids, skipped: series.count - ids.count)
    }

    private func scheduleNextRun() {
        let request = BGProcessingTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = batch == nil
            ? Self.nextRun(after: .now, calendar: .autoupdatingCurrent)
            : nil
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(request)
    }

    private func resetRunState() {
        operation = nil
        pendingRequest = nil
        isRunning = false
        isStopping = false
    }

    private func setStatus(_ value: String) {
        status = value
        UserDefaults.standard.set(value, forKey: Self.statusKey)
    }
}
