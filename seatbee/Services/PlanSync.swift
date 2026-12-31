import Foundation
import Network
import Supabase

/// One stored plan row, as raw JSON.
struct PlanRow {
    let data: JSONObject
    let updatedAt: String
}

protocol PlanRemote {
    func fetchRow(id: String) async throws -> PlanRow
    /// Writes only if the row still carries `stamp`. Returns the new stamp, or
    /// nil if nothing was written.
    func write(_ plan: SeatingPlan, data: JSONObject, ifStamp stamp: String) async throws -> String?
}

/// Every plan save goes through here: one at a time per plan, newest wins, and
/// anything that fails is kept and tried again until it is stored.
@Observable
final class PlanSync {
    enum Status: Equatable {
        case saved, saving
        case waiting      // not stored yet, will retry
        case notAllowed   // the server won't accept edits from this account
    }
    enum SyncError: LocalizedError {
        case notAllowed, busy
        var errorDescription: String? {
            switch self {
            case .notAllowed: return "You don't have permission to change this plan."
            case .busy: return "Someone else is editing this plan right now. We'll keep trying."
            }
        }
    }

    private(set) var status: Status = .saved
    /// Someone else's edits were combined with ours; the screen is out of date.
    @ObservationIgnored var onRemoteChange: ((String) -> Void)?

    @ObservationIgnored private let remote: PlanRemote
    @ObservationIgnored private let retryDelays: [Double]
    @ObservationIgnored private var rows: [String: PlanRow] = [:]          // plan ID → newest stored copy we know
    @ObservationIgnored private var bases: [String: JSONObject] = [:]      // sync token → how this app last saw it
    @ObservationIgnored private var tokens: [String: [String]] = [:]       // plan ID → its tokens, oldest first
    @ObservationIgnored private var pending: [String: (plan: SeatingPlan, version: Int)] = [:]
    @ObservationIgnored private var version = 0
    @ObservationIgnored private var tails: [String: Task<Void, Error>] = [:]
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private let network = NWPathMonitor()

    init(remote: PlanRemote, retryDelays: [Double] = [3, 10, 30], watchNetwork: Bool = true) {
        self.remote = remote
        self.retryDelays = retryDelays
        guard watchNetwork else { return }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.retryNow() }
        }
        network.start(queue: .global(qos: .utility))
    }

    func hasUnsaved(_ planId: String) -> Bool { pending[planId] != nil }

    // MARK: Loading

    /// Call with every plan read from the server. Returns the copy to show:
    /// edits that haven't been stored yet win over what the server has.
    func loaded(_ plan: SeatingPlan, row: PlanRow) -> SeatingPlan {
        if let mine = pending[plan.id]?.plan { return mine }
        var plan = plan
        if let known = rows[plan.id], known.data == row.data, let token = tokens[plan.id]?.last,
           let encoded = try? plan.encodedData(), bases[token] == encoded {
            plan.syncToken = token // nothing new: keep undo history valid
        } else {
            let token = UUID().uuidString
            plan.syncToken = token
            bases[token] = try? plan.encodedData()
            tokens[plan.id, default: []].append(token)
            while tokens[plan.id]!.count > 4 { bases[tokens[plan.id]!.removeFirst()] = nil }
        }
        rows[plan.id] = row
        return plan
    }

    // MARK: Saving

    func save(_ plan: SeatingPlan) async throws {
        version += 1
        pending[plan.id] = (plan, version)
        status = .saving
        try await flush(plan.id)
    }

    func retryNow() {
        retry?.cancel()
        retry = nil
        for id in pending.keys { Task { try? await flush(id) } }
    }

    /// Forget everything, e.g. on sign-out.
    func reset() {
        retry?.cancel(); retry = nil
        pending = [:]; rows = [:]; bases = [:]; tokens = [:]; failures = 0
        status = .saved
    }

    private func flush(_ id: String) async throws {
        let previous = tails[id]
        let task = Task { @MainActor in
            _ = await previous?.result
            // An earlier turn may already have stored the newest version.
            guard let item = self.pending[id] else { return }
            do {
                try await self.store(item.plan)
                if self.pending[id]?.version == item.version { self.pending[id] = nil }
                self.failures = 0
                if self.pending.isEmpty { self.status = .saved }
            } catch SyncError.notAllowed {
                self.pending[id] = nil
                self.status = .notAllowed
                throw SyncError.notAllowed
            } catch {
                self.status = .waiting
                self.scheduleRetry()
                throw error
            }
        }
        tails[id] = task
        try await task.value
    }

    private func scheduleRetry() {
        guard retry == nil, !retryDelays.isEmpty else { return }
        let delay = retryDelays[min(failures, retryDelays.count - 1)]
        failures += 1
        retry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.retryNow()
        }
    }

    private func store(_ plan: SeatingPlan) async throws {
        let mine = try plan.encodedData()
        var row: PlanRow
        if let known = rows[plan.id] { row = known } else { row = try await remote.fetchRow(id: plan.id) }
        let token = plan.syncToken ?? ""
        // Without a starting point everything in `mine` counts as ours, but
        // fields we don't know still survive.
        let base = bases[token] ?? [:]
        var combined = false

        for _ in 0..<5 {
            let data = PlanMerge.merge(base: base, mine: mine, theirs: row.data)
            if let stamp = try await remote.write(plan, data: data, ifStamp: row.updatedAt) {
                rows[plan.id] = PlanRow(data: data, updatedAt: stamp)
                if bases[token] != nil { bases[token] = mine }
                if combined { onRemoteChange?(plan.id) }
                return
            }
            let fresh = try await remote.fetchRow(id: plan.id)
            // Nothing moved, yet the write was refused: not ours to edit.
            if fresh.updatedAt == row.updatedAt { throw SyncError.notAllowed }
            if fresh.data != row.data { combined = true }
            row = fresh
            rows[plan.id] = fresh
        }
        throw SyncError.busy
    }
}
