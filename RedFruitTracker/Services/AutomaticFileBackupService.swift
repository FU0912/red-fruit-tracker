import BackgroundTasks
import Foundation
import SwiftData

enum AutomaticFileBackupService {
    static let taskIdentifier = "com.f.redfruittracker.automatic-file-backup"
    static let statusKey = "redFruitTracker.automaticFileBackupStatus"
    private static let lastBackupDayKey = "redFruitTracker.automaticFileBackupLastDay"
    @MainActor private static var isWriting = false

    static func register(container: ModelContainer) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            run(processingTask, container: container)
        }
        scheduleNextRun()
    }

    static func scheduleNextRun(now: Date = .now, calendar: Calendar = .autoupdatingCurrent) {
        guard BackupDestination.automatic.isConfigured else { return }
        let startOfToday = calendar.startOfDay(for: now)
        let nextMidnight = calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? now.addingTimeInterval(24 * 60 * 60)
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = nextMidnight
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    static func recordSuccess(at date: Date, calendar: Calendar = .autoupdatingCurrent) {
        UserDefaults.standard.set(dayKey(for: date, calendar: calendar), forKey: lastBackupDayKey)
        UserDefaults.standard.set("上次自动备份 \(BackupDestination.timestamp(date, calendar: calendar))", forKey: statusKey)
        scheduleNextRun()
    }

    @MainActor
    static func runIfDue(
        context: ModelContext,
        now: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) async {
        guard UserDefaults.standard.string(forKey: lastBackupDayKey) != dayKey(for: now, calendar: calendar),
              BackupDestination.automatic.isConfigured,
              !isWriting else { return }
        do {
            try await writeBackup(context: context, now: now, calendar: calendar)
        } catch {
            UserDefaults.standard.set("自动备份失败：\(error.localizedDescription)", forKey: statusKey)
        }
    }

    @MainActor
    static func writeBackup(
        context: ModelContext,
        now: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) async throws {
        guard !isWriting else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "已有自动备份正在进行。"])
        }
        isWriting = true
        defer { isWriting = false }
        let archive = try LibraryBackupArchive.export(from: context, exportedAt: now)
        try await Task.detached(priority: .utility) {
            try BackupDestination.automatic.write(archive, calendar: calendar)
        }.value
        recordSuccess(at: now, calendar: calendar)
    }

    private static func run(_ task: BGTask, container: ModelContainer) {
        scheduleNextRun()
        let operation = Task { @MainActor in
            await runIfDue(context: container.mainContext)
            let succeeded = UserDefaults.standard.string(forKey: lastBackupDayKey) == dayKey(for: .now, calendar: .autoupdatingCurrent)
            task.setTaskCompleted(success: succeeded)
        }
        task.expirationHandler = { operation.cancel() }
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
