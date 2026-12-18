import Foundation
import Observation

struct Checkpoint: Codable {
    var cursor: Data?
    var sentIDs = Set<String>()
    var balance: Event?
}

struct Outbox: Codable {
    let destination: Destination
    var checkpoints: [String: Checkpoint] = [:]
    var queue: [Batch] = []
    var automatic = false
    var paused = false
    var lastSuccess: Date?
    var failure: Failure?
    var attempts = 0
    var retryAt: Date?

    mutating func enqueue(_ changes: Changes, account: WalletAccount, now: Date) {
        let projection = destination.projection
        guard projection.scope.accounts.contains(account.id) else { return }
        var checkpoint = checkpoints[account.id] ?? Checkpoint()
        var events = [Event]()
        for entry in changes.entries where entry.account == account.id && projection.scope.includes(entry, now: now) {
            events.append(projection.upsert(entry))
            checkpoint.sentIDs.insert(entry.id)
        }
        for id in changes.deleted where checkpoint.sentIDs.remove(id) != nil {
            events.append(projection.deletion(account: account.id, id: id))
        }
        if let balance = projection.balance(account), checkpoint.balance != balance {
            events.append(balance)
            checkpoint.balance = balance
        }
        checkpoint.cursor = changes.cursor
        checkpoints[account.id] = checkpoint
        for start in stride(from: 0, to: events.count, by: 100) {
            queue.append(Batch(Array(events[start...].prefix(100))))
        }
    }

    // Re-read current access even when retrying a previously authorized payload.
    func permits(_ ledger: Ledger) -> Bool {
        let scope = destination.scope
        guard scope.accounts.isSubset(of: Set(ledger.accounts.map(\.id))) else { return false }
        let pending = Set(queue.flatMap(\.events).compactMap { $0["op"] == "transaction.upsert" ? $0["transaction_id"] : nil })
        if pending.isEmpty { return true }
        let projection = destination.projection
        let visible = ledger.entries.lazy.filter { scope.includes($0, now: ledger.refreshed) }
            .map { projection.identifier($0.account, transaction: $0.id) }
        return pending.isSubset(of: Set(visible))
    }
}

protocol Vault {
    func read() throws -> String
    func write(_ token: String) throws
    func remove() throws
}

struct Disk {
    let directory: URL
    private var file: URL { directory.appendingPathComponent("outbox.json") }

    func load() throws -> Outbox? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(Outbox.self, from: Data(contentsOf: file))
    }

    func save(_ state: Outbox?) throws {
        guard let state else {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        // A single atomic replacement commits history tokens and their resulting batches.
        try JSONEncoder().encode(state).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

@Observable @MainActor
final class Delivery {
    private(set) var state: Outbox?
    private(set) var problem: Failure?
    private(set) var busy = false
    private let disk: Disk
    private let vault: Vault
    private let transport: Transport
    private var generation = UUID()
    private var active: Task<Response, Error>?

    init(disk: Disk, vault: Vault, transport: Transport = HTTPS()) {
        self.disk = disk
        self.vault = vault
        self.transport = transport
        do { state = try disk.load() } catch { problem = .storage }
    }

    private func commit(_ next: Outbox?) throws {
        do { try disk.save(next) } catch { throw Failure.storage }
        state = next
    }

    func test(url: URL, token: String) async throws {
        let response = try await transport.post(url: url, token: token, batch: .test)
        if let failure = response.failure { throw failure }
    }

    func approve(_ destination: Destination, token: String) throws {
        guard destination.source == .demo, state == nil, Destination.validate(destination.url.absoluteString) == destination.url,
              !destination.scope.accounts.isEmpty else { throw Failure.rejected }
        try vault.write(token)
        do { try commit(Outbox(destination: destination)) }
        catch { try? vault.remove(); throw error }
        problem = nil
    }

    func replaceToken(_ token: String) throws {
        guard var next = state, next.failure == .credentials else { throw Failure.credentials }
        try vault.write(token)
        next.failure = nil
        next.paused = false
        try commit(next)
    }

    func disconnect() {
        generation = UUID()
        active?.cancel()
        state = nil
        problem = nil
        do { try disk.save(nil) } catch { problem = .storage }
        do { try vault.remove() } catch { problem = .storage }
    }

    func revoke() {
        disconnect()
        if problem == nil { problem = .access }
    }

    func configure(automatic: Bool, paused: Bool) {
        guard var next = state, next.failure != .credentials else { return }
        if paused || !automatic {
            generation = UUID()
            active?.cancel()
        }
        next.paused = paused
        next.automatic = automatic
        do { try commit(next) } catch { problem = .storage }
    }

    func run(source: LedgerSource, kind: SourceKind, manual: Bool) async {
        guard kind == .demo, !busy, let initial = state, initial.destination.source == kind,
              initial.failure != .credentials, !initial.paused, (manual || initial.automatic),
              initial.retryAt.map({ $0 <= Date() }) ?? true else { return }
        busy = true
        problem = nil
        let runID = generation
        defer { busy = false; active = nil }
        var retryAfter: String?
        do {
            let ledger = try await source.snapshot()
            guard generation == runID else { return }
            guard initial.permits(ledger) else { throw AccessError.revoked }
            for account in ledger.accounts where initial.destination.scope.accounts.contains(account.id) {
                try Task.checkCancellation()
                let delta = try await source.changes(account: account.id, since: initial.checkpoints[account.id]?.cursor)
                guard generation == runID, var next = state else { return }
                next.enqueue(delta, account: account, now: ledger.refreshed)
                try commit(next)
            }
            while let batch = state?.queue.first {
                try Task.checkCancellation()
                let fresh = try await source.snapshot()
                guard generation == runID, let current = state else { return }
                guard current.permits(fresh), current.destination == initial.destination else { throw AccessError.revoked }
                let token = try vault.read()
                let send = Task {
                    try await transport.post(url: current.destination.url, token: token, batch: batch)
                }
                active = send
                let result = try await withTaskCancellationHandler { try await send.value } onCancel: { send.cancel() }
                guard generation == runID, var next = state else { return }
                if let failure = result.failure {
                    retryAfter = result.retryAfter
                    throw failure
                }
                next.queue.removeFirst()
                next.failure = nil
                next.retryAt = nil
                next.attempts = 0
                next.lastSuccess = Date()
                try commit(next)
            }
        } catch {
            guard generation == runID, !Task.isCancelled, var next = state else { return }
            if error is AccessError { revoke(); return }
            let failure = error as? Failure ?? .network
            next.failure = failure
            if failure.transient {
                next.retryAt = Response.retryDate(retryAfter, now: Date(), attempt: next.attempts)
                next.attempts = min(8, next.attempts + 1)
            } else {
                next.paused = true
            }
            do { try commit(next) } catch { problem = .storage }
        }
    }
}
