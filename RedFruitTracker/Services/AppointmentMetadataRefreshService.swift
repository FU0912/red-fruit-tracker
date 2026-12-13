import BackgroundTasks
import Foundation
import SwiftData

enum AppointmentRefreshGate {
    static func shouldRefresh(
        appointmentDate: Date,
        lastAttemptedAppointmentDate: Date?,
        lastAttemptAt: Date?,
        now: Date,
        retryInterval: TimeInterval = AppointmentRefreshGate.retryDelay
    ) -> Bool {
        guard appointmentDate <= now else { return false }
        guard lastAttemptedAppointmentDate == appointmentDate,
              let lastAttemptAt else { return true }
        return now.timeIntervalSince(lastAttemptAt) >= retryInterval
    }

    static let retryDelay: TimeInterval = 24 * 60 * 60

    static func nextCheck(appointmentDate: Date, lastDate: Date?, lastAttempt: Date?) -> Date {
        guard appointmentDate == lastDate, let lastAttempt else { return appointmentDate }
        return max(appointmentDate, lastAttempt.addingTimeInterval(retryDelay))
    }
}

@MainActor
enum AppointmentMetadataRefreshService {
    private nonisolated static let taskID = "com.f.redfruittracker.appointment-refresh"
    private static let attemptKeyPrefix = "redFruitTracker.appointmentRefreshAttempt"
    private static var activeSeriesIDs = Set<String>()
    private static var container: ModelContainer?

    static func register(container: ModelContainer) {
        self.container = container
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: .main) { task in
            Task { @MainActor in
                guard let task = task as? BGProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                let work = Task { @MainActor in
                    await refreshDueAppointments(in: container.mainContext)
                    task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = { work.cancel() }
            }
        }
        reschedule()
    }

    static func reschedule() {
        guard let container,
              let personalRecords = try? container.mainContext.fetch(FetchDescriptor<PersonalRecord>()) else { return }
        let next = personalRecords.compactMap { personal -> Date? in
            guard personal.nextSeasonDateUnknown != true, let date = personal.nextSeasonDate else { return nil }
            let last = lastAttempt(for: personal.sourceSeriesID)
            return AppointmentRefreshGate.nextCheck(appointmentDate: date, lastDate: last.date, lastAttempt: last.time)
        }.min()
        guard let next else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskID)
            return
        }
        let request = BGProcessingTaskRequest(identifier: taskID)
        request.earliestBeginDate = max(next, .now.addingTimeInterval(60))
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(request)
    }

    static func refreshDueAppointments(in context: ModelContext, now: Date = .now) async {
        guard !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        defer { reschedule() }
        guard let personalRecords = try? context.fetch(FetchDescriptor<PersonalRecord>()),
              let seriesRecords = try? context.fetch(FetchDescriptor<SeriesRecord>()) else { return }

        let seriesByID = Dictionary(
            seriesRecords.map { ($0.sourceSeriesID, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for personal in personalRecords {
            guard !Task.isCancelled else { return }
            guard personal.nextSeasonDateUnknown != true,
                  let appointmentDate = personal.nextSeasonDate,
                  let series = seriesByID[personal.sourceSeriesID],
                  !series.isDeleted,
                  activeSeriesIDs.insert(series.sourceSeriesID).inserted else { continue }

            defer { activeSeriesIDs.remove(series.sourceSeriesID) }

            let sourceID = personal.sourceSeriesID
            let last = lastAttempt(for: sourceID)
            guard AppointmentRefreshGate.shouldRefresh(
                appointmentDate: appointmentDate,
                lastAttemptedAppointmentDate: last.date,
                lastAttemptAt: last.time,
                now: now
            ) else { continue }

            do {
                switch try await MetadataRefreshService.refresh(series, in: context) {
                case .updated:
                    recordAttempt(for: sourceID, appointmentDate: appointmentDate, at: now)
                    RecentSeriesWidgetSnapshot.refresh(context: context)
                case .removed:
                    break
                case .alreadyRunning:
                    break
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                recordAttempt(for: sourceID, appointmentDate: appointmentDate, at: now)
            }
        }
    }

    private static func lastAttempt(for sourceID: String) -> (date: Date?, time: Date?) {
        let defaults = UserDefaults.standard
        return (defaults.object(forKey: attemptDateKey(for: sourceID)) as? Date,
                defaults.object(forKey: attemptTimeKey(for: sourceID)) as? Date)
    }

    private static func recordAttempt(for sourceID: String, appointmentDate: Date, at now: Date) {
        UserDefaults.standard.set(appointmentDate, forKey: attemptDateKey(for: sourceID))
        UserDefaults.standard.set(now, forKey: attemptTimeKey(for: sourceID))
    }

    private static func attemptDateKey(for seriesID: String) -> String {
        "\(attemptKeyPrefix).\(seriesID).date"
    }

    private static func attemptTimeKey(for seriesID: String) -> String {
        "\(attemptKeyPrefix).\(seriesID).time"
    }
}
