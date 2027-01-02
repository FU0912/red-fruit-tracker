import Foundation
import SwiftData

private struct ServerSyncBaseline: Codable, Sendable {
    let revision: Int
    let snapshot: ServerSyncSnapshot
}

@MainActor
final class AutomaticServerSyncCoordinator {
    static let shared = AutomaticServerSyncCoordinator()

    private static let baselineKey = "redFruitTracker.serverSyncBaseline.v1"
    private var scheduledTask: Task<Void, Never>?
    private var isApplyingRemoteChanges = false
    private var isMutationInProgress = false

    func schedule(context: ModelContext, delayNanoseconds: UInt64 = 1_000_000_000) {
        guard !isApplyingRemoteChanges, !isMutationInProgress else { return }
        scheduledTask?.cancel()
        scheduledTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            await self?.reconcile(context: context)
        }
    }

    func reconcile(context: ModelContext) async {
        guard let client = configuredClient() else { return }
        do {
            let actor = ServerSyncSnapshotActor(modelContainer: context.container)
            let local = try await actor.export()
            let baseline = readBaseline()
            let remoteResponse = try await client.download(
                protocolVersion: 2,
                sinceRevision: baseline?.revision
            )
            let remote = remoteResponse.snapshot
                ?? (remoteResponse.unchanged == true ? baseline?.snapshot : nil)
            let remoteRevision = remoteResponse.revision ?? baseline?.revision ?? 0

            guard let remote else {
                let response = try await client.upload(local)
                writeBaseline(ServerSyncBaseline(revision: response.revision, snapshot: local))
                return
            }

            let base = baseline?.snapshot ?? remote
            let localChanges = snapshotDelta(from: base, to: local)
            let remoteChanges = baseline.map { snapshotDelta(from: $0.snapshot, to: remote) }
            let conflicts = conflictingKeys(localChanges: localChanges, remoteChanges: remoteChanges)

            if conflicts.isEmpty, hasChanges(localChanges) {
                _ = try await client.patch(localChanges, baseRevision: remoteRevision)
            }

            let latestResponse = try await client.download(protocolVersion: 2)
            guard let latest = latestResponse.snapshot else { return }
            if conflicts.isEmpty {
                let applyBase = baseline?.snapshot ?? local
                let remoteChangesToApply = snapshotDelta(from: applyBase, to: latest)
                if hasChanges(remoteChangesToApply) {
                    isApplyingRemoteChanges = true
                    defer { isApplyingRemoteChanges = false }
                    try remoteChangesToApply.apply(to: context)
                }
            }
            writeBaseline(ServerSyncBaseline(
                revision: latestResponse.revision ?? remoteRevision,
                snapshot: latest
            ))
        } catch is CancellationError {
            return
        } catch {
            // Automatic sync is best effort. The manual sync screen remains available.
        }
    }

    func trashSeries(_ sourceSeriesID: String) async throws {
        guard let client = configuredClient() else { throw ServerSyncError.missingAPIKey }
        scheduledTask?.cancel()
        isMutationInProgress = true
        defer { isMutationInProgress = false }
        let response = try await client.download(protocolVersion: 2)
        let revision = response.revision ?? 0
        _ = try await client.trashSeries(sourceSeriesID, baseRevision: revision)
        UserDefaults.standard.removeObject(forKey: Self.baselineKey)
    }

    func restoreTrash(_ trashID: String, context: ModelContext) async throws {
        guard let client = configuredClient() else { throw ServerSyncError.missingAPIKey }
        scheduledTask?.cancel()
        isMutationInProgress = true
        defer { isMutationInProgress = false }
        _ = try await client.restoreTrash(trashID)
        UserDefaults.standard.removeObject(forKey: Self.baselineKey)
        await reconcile(context: context)
    }

    private func configuredClient() -> ServerSyncClient? {
        let storedURL = UserDefaults.standard.string(forKey: "redFruitTracker.serverSyncURL")
        let url = storedURL?.contains("sslip.io") == true
            ? ServerSyncViewModel.defaultServerURL
            : (storedURL ?? ServerSyncViewModel.defaultServerURL)
        guard let key = ServerSyncKeychain.read(), !key.isEmpty else { return nil }
        return try? ServerSyncClient(serverURL: url, apiKey: key)
    }

    private func readBaseline() -> ServerSyncBaseline? {
        guard let data = UserDefaults.standard.data(forKey: Self.baselineKey) else { return nil }
        return try? JSONDecoder().decode(ServerSyncBaseline.self, from: data)
    }

    private func writeBaseline(_ baseline: ServerSyncBaseline) {
        guard let data = try? JSONEncoder().encode(baseline) else { return }
        UserDefaults.standard.set(data, forKey: Self.baselineKey)
    }
}

private func hasChanges(_ snapshot: ServerSyncSnapshot) -> Bool {
    !snapshot.series.isEmpty || !snapshot.seasons.isEmpty || !snapshot.episodes.isEmpty
        || !snapshot.personalRecords.isEmpty || !snapshot.officialSnapshots.isEmpty
        || !snapshot.importInboxItems.isEmpty || !snapshot.updateNotifications.isEmpty
}

private func snapshotDelta(from old: ServerSyncSnapshot, to new: ServerSyncSnapshot) -> ServerSyncSnapshot {
    ServerSyncSnapshot(
        schemaVersion: new.schemaVersion,
        exportedAt: new.exportedAt,
        series: recordDelta(old.series, new.series, key: { $0.sourceSeriesID }),
        seasons: recordDelta(old.seasons, new.seasons, key: { $0.sourceSeasonKey }),
        episodes: recordDelta(old.episodes, new.episodes, key: { $0.sourceVid }),
        personalRecords: recordDelta(old.personalRecords, new.personalRecords, key: { $0.sourceSeriesID }),
        officialSnapshots: recordDelta(old.officialSnapshots, new.officialSnapshots, key: { "\($0.sourceSeriesID)#\($0.capturedAt.timeIntervalSinceReferenceDate)" }),
        importInboxItems: recordDelta(old.importInboxItems, new.importInboxItems, key: { $0.originalURL }),
        updateNotifications: recordDelta(old.updateNotifications, new.updateNotifications, key: { $0.id })
    )
}

private func recordDelta<T: Equatable, K: Hashable>(
    _ old: [T], _ new: [T], key: (T) -> K
) -> [T] {
    let oldByKey = old.reduce(into: [K: T]()) { result, item in
        result[key(item)] = item
    }
    return new.filter { oldByKey[key($0)] != $0 }
}

private func conflictingKeys(
    localChanges: ServerSyncSnapshot,
    remoteChanges: ServerSyncSnapshot?
) -> Set<String> {
    guard let remoteChanges else { return [] }
    var conflicts = Set<String>()
    func compare<T: Equatable, K: Hashable>(_ local: [T], _ remote: [T], key: (T) -> K) {
        let remoteByKey = remote.reduce(into: [K: T]()) { result, item in
            result[key(item)] = item
        }
        for item in local {
            if let other = remoteByKey[key(item)], other != item {
                conflicts.insert(String(describing: key(item)))
            }
        }
    }
    compare(localChanges.series, remoteChanges.series, key: { $0.sourceSeriesID })
    compare(localChanges.seasons, remoteChanges.seasons, key: { $0.sourceSeasonKey })
    compare(localChanges.episodes, remoteChanges.episodes, key: { $0.sourceVid })
    compare(localChanges.personalRecords, remoteChanges.personalRecords, key: { $0.sourceSeriesID })
    compare(localChanges.officialSnapshots, remoteChanges.officialSnapshots, key: { "\($0.sourceSeriesID)#\($0.capturedAt)" })
    compare(localChanges.importInboxItems, remoteChanges.importInboxItems, key: { $0.originalURL })
    compare(localChanges.updateNotifications, remoteChanges.updateNotifications, key: { $0.id })
    return conflicts
}
