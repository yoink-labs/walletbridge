import XCTest
@testable import WalletCore

private let now = try! Date("2026-12-18T12:00:00Z", strategy: .iso8601)
private let report = Reporting(zone: .gmt)
private let demo = DemoSource(now: now, zone: .gmt)
private let scope = Scope(accounts: ["demo-card", "demo-savings", "demo-cash"],
                          start: report.month(now), end: nil, zone: .gmt)
private let destination = Destination(url: URL(string: "https://example.org/wallet/events")!, source: .demo, scope: scope)

final class CoreTests: XCTestCase {
    func testSummary() async throws {
        var ledger = try await demo.snapshot()
        let current = report.summary(ledger, month: now)
        XCTAssertEqual(current.spending, Decimal(68829) / 100)
        XCTAssertNil(current.change)
        XCTAssertEqual(current.review.count, 1)
        XCTAssertEqual(current.transactions.filter { $0.merchant == "Café Luna" }.count, 2)
        let prior = report.month(now, offset: -1)
        XCTAssertEqual(report.summary(ledger, month: prior).change, Decimal(-1063) / 100)
        ledger.completeFrom = nil
        XCTAssertNil(report.summary(ledger, month: prior).change)
        XCTAssertEqual(report.summary(Ledger(), month: prior).spending, 0)
    }

    func testSignPrecisionAndDayBoundaries() {
        XCTAssertEqual(Entry.signed(12, debit: true), -12)
        XCTAssertEqual(Entry.signed(12, debit: false), 12)
        XCTAssertEqual(Projection.decimal(Decimal(string: "-12000000000000.01009")!), "-12000000000000.01009")
        XCTAssertEqual(Projection.decimal(12), "12.00")
        var range = scope
        range.zone = TimeZone(identifier: "America/New_York")!
        range.start = now
        range.end = now
        func included(_ instant: String) -> Bool {
            let entry = Entry(id: "a", account: "demo-card", date: try! Date(instant, strategy: .iso8601),
                              amount: -1, currency: "USD", status: .posted, merchant: nil, category: .purchase)
            return range.includes(entry, now: now)
        }
        XCTAssertFalse(included("2026-12-18T04:59:59Z"))
        XCTAssertTrue(included("2026-12-18T05:00:00Z"))
        XCTAssertTrue(included("2026-12-19T04:59:59Z"))
        XCTAssertFalse(included("2026-12-19T05:00:00Z"))
    }

    func testFilesRoundTrip() async throws {
        let ledger = try await demo.snapshot()
        var fields = scope
        fields.category = true
        fields.balances = true
        let projection = Projection(scope: fields, namespace: "local-files")
        let csv = projection.file(ledger, format: .csv)
        let json = projection.file(ledger, format: .json)
        let csvText = String(decoding: try csv.data(), as: UTF8.self)
        XCTAssertTrue(csvText.contains("\"'=Unrecognized\""))
        XCTAssertTrue(csvText.contains("\"Paper, Ink & \"\"More\"\"\""))
        XCTAssertTrue(csvText.contains("麺"))
        XCTAssertTrue(csv.balances.isEmpty)
        XCTAssertEqual(json.balances.count, 3)
        XCTAssertEqual(csv.transactions, json.transactions)
        XCTAssertEqual(json.transactions.count, 15)
        let decoded = try JSONDecoder().decode(Batch.self, from: json.data())
        XCTAssertTrue(decoded.events.contains { $0["merchant"] == "=Unrecognized" })
        XCTAssertTrue(decoded.events.allSatisfy { $0["status"] != "pending" })
        let purchases = csv.transactions.filter { ["purchase", "refund"].contains($0["category"]) }
        XCTAssertEqual(-purchases.reduce(Decimal.zero) { $0 + Decimal(string: $1["amount"]!)! },
                       report.summary(ledger, month: now).spending)
        XCTAssertEqual(Set(purchases.compactMap { $0["transaction_id"] }).count, purchases.count)
        XCTAssertEqual(csv.csvRow(["merchant": "  +SUM(1,2)"]).contains("'  +SUM"), true)
        XCTAssertFalse(csv.csvRow(["amount": "-2.00"]).contains("'"))
        if let folder = ProcessInfo.processInfo.environment["FIXTURE_OUTPUT"] {
            let url = URL(fileURLWithPath: folder)
            try csv.data().write(to: url.appendingPathComponent("demo.csv"))
            try Batch(decoded.events, id: "fixture-2026-12").encoded().write(to: url.appendingPathComponent("demo.json"))
            try Batch.test.encoded().write(to: url.appendingPathComponent("test.json"))
        }
    }

    func testFieldSelectionAndNamespace() async throws {
        var narrow = scope
        narrow.merchant = false
        narrow.accounts = ["demo-cash"]
        let projection = Projection(scope: narrow, namespace: "another")
        let file = projection.file(try await demo.snapshot(), format: .json)
        XCTAssertEqual(file.transactions.count, 3)
        XCTAssertTrue(file.transactions.allSatisfy { $0["merchant"] == nil && $0["category"] == nil })
        XCTAssertNotEqual(projection.identifier("demo-cash"), destination.projection.identifier("demo-cash"))
        XCTAssertTrue(file.balances.isEmpty)
        narrow.accounts = []
        let empty = Projection(scope: narrow, namespace: "empty").file(Ledger(), format: .csv)
        XCTAssertEqual(try empty.data(), Data((empty.columns.joined(separator: ",") + "\r\n").utf8))
    }

    func testDestinationAndRedirects() async throws {
        for url in ["http://a", "https://a#fragment", "https://u:p@host", "https://@host", "https://a?token=x",
                    "https://", "https://a:99999/", "https://a\\@evil", "https://a\nheader"] {
            XCTAssertNil(Destination.validate(url), url)
        }
        let url = try XCTUnwrap(Destination.validate("https://example.org:8443/events"))
        let client = HTTPS()
        let task = URLSession.shared.dataTask(with: url)
        let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil)!
        client.urlSession(.shared, task: task, willPerformHTTPRedirection: response,
                                                 newRequest: URLRequest(url: URL(string: "https://another.test")!)) { XCTAssertNil($0) }
        XCTAssertEqual(Response(status: 307).failure, .rejected)
        XCTAssertEqual(Response(status: 403).failure, .credentials)
        XCTAssertEqual(Response(status: 500).failure, .server)
        XCTAssertEqual(Response.retryDate("120", now: now, attempt: 1), now.addingTimeInterval(120))
        XCTAssertEqual(Response.retryDate("Fri, 18 Dec 2026 12:30:00 GMT", now: now, attempt: 1), now.addingTimeInterval(1800))
        XCTAssertEqual(Response.retryDate(nil, now: now, attempt: 100, jitter: 1), now.addingTimeInterval(3600))
    }

    func testExplicitDeletionsOnly() async throws {
        var outbox = Outbox(destination: destination)
        let ledger = try await demo.snapshot()
        let account = ledger.accounts[0]
        let changes = try await demo.changes(account: account.id, since: nil)
        outbox.enqueue(changes, account: account, now: now)
        let id = try XCTUnwrap(outbox.checkpoints[account.id]?.sentIDs.first)
        outbox.queue = []
        outbox.enqueue(Changes(), account: account, now: now)
        XCTAssertTrue(outbox.queue.isEmpty)
        outbox.enqueue(Changes(deleted: [id, "outside"]), account: account, now: now)
        XCTAssertEqual(outbox.queue.first?.events, [destination.projection.deletion(account: account.id, id: id)])
    }
}

private final class MemoryVault: Vault {
    var value = ""
    func read() throws -> String { value }
    func write(_ token: String) throws { value = token }
    func remove() throws { value = "" }
}

private actor Mock: Transport {
    var requests = [Batch]()
    var statuses: [Int]
    init(_ statuses: [Int]) { self.statuses = statuses }
    func post(url: URL, token: String, batch: Batch) async throws -> Response {
        XCTAssertEqual(url, destination.url)
        requests.append(batch)
        guard !statuses.isEmpty else { throw Failure.network }
        return Response(status: statuses.removeFirst())
    }
}

@MainActor
final class DeliveryTests: XCTestCase {
    private let vault = MemoryVault()
    private var disk: Disk {
        Disk(directory: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../.build/test-outbox-\(name)", isDirectory: true))
    }

    func testOptInPauseAndRevocation() async throws {
        let mock = Mock([])
        let sync = Delivery(disk: disk, vault: vault, transport: mock)
        defer { sync.disconnect() }
        await sync.run(source: demo, kind: .demo, manual: true)
        try sync.approve(destination, token: "fixture")
        await sync.run(source: demo, kind: .demo, manual: false)
        await sync.run(source: demo, kind: .wallet, manual: true)
        sync.configure(automatic: true, paused: true)
        await sync.run(source: demo, kind: .demo, manual: true)
        let before = await mock.requests
        XCTAssertTrue(before.isEmpty)
        sync.configure(automatic: true, paused: false)
        await sync.run(source: demo, kind: .demo, manual: true)
        XCTAssertFalse(try XCTUnwrap(disk.load()).queue.isEmpty)
        XCTAssertEqual(sync.state?.failure, .network)
        sync.revoke()
        XCTAssertNil(try disk.load())
        XCTAssertTrue(vault.value.isEmpty)
        XCTAssertNil(sync.state)
    }

    func testRestartAfterLostAcknowledgment() async throws {
        let mock = Mock([204, 401, 204, 204])
        let first = Delivery(disk: disk, vault: vault, transport: mock)
        defer { first.disconnect() }
        try first.approve(destination, token: "fixture")
        await first.run(source: demo, kind: .demo, manual: true)
        XCTAssertNotNil(first.state?.lastSuccess)
        XCTAssertEqual(first.state?.failure, .credentials)
        XCTAssertTrue(try XCTUnwrap(first.state?.paused))
        let persisted = try XCTUnwrap(disk.load())
        XCTAssertEqual(persisted.checkpoints.count, 3)
        let resumed = Delivery(disk: disk, vault: vault, transport: mock)
        try resumed.replaceToken("replacement")
        await resumed.run(source: demo, kind: .demo, manual: true)
        let requests = await mock.requests
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(try requests[1].encoded(), try requests[2].encoded())
        XCTAssertTrue(try XCTUnwrap(disk.load()).queue.isEmpty)
        XCTAssertNil(resumed.state?.failure)
        resumed.disconnect()
        XCTAssertTrue(vault.value.isEmpty)
    }
}

private struct RevokedSource: LedgerSource {
    func authorize() async throws { throw AccessError.revoked }
    func snapshot() async throws -> Ledger { Ledger() }
    func changes(account: String, since cursor: Data?) async throws -> Changes {
        XCTFail("Must check authorization before reading history")
        throw AccessError.revoked
    }
}

extension DeliveryTests {
    func testOfflineQueueAfterAccessLoss() async throws {
        let mock = Mock([])
        let sync = Delivery(disk: disk, vault: vault, transport: mock)
        defer { sync.disconnect() }
        try sync.approve(destination, token: "fixture")
        await sync.run(source: demo, kind: .demo, manual: true)
        XCTAssertNotNil(sync.state?.retryAt)
        var saved = try XCTUnwrap(disk.load())
        saved.retryAt = .distantPast
        try disk.save(saved)
        let restored = Delivery(disk: disk, vault: vault, transport: mock)
        await restored.run(source: RevokedSource(), kind: .demo, manual: true)
        XCTAssertNil(try disk.load())
        XCTAssertEqual(restored.problem, .access)
        let sent = await mock.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(vault.value.isEmpty)
    }

    func testBatchBoundariesAndAtomicCursor() throws {
        var outbox = Outbox(destination: destination)
        let records = (0..<205).map { index in
            Entry(id: String(index), account: "demo-card", date: now, amount: -1,
                  currency: "USD", status: .posted, merchant: nil, category: .purchase)
        }
        let cursor = Data([1, 2])
        outbox.enqueue(Changes(cursor: cursor, entries: records),
                       account: WalletAccount(id: "demo-card", name: "Card"), now: now)
        try disk.save(outbox)
        defer { try? disk.save(nil) }
        let restored = try XCTUnwrap(disk.load())
        XCTAssertEqual(restored.queue.map { $0.events.count }, [100, 100, 5])
        XCTAssertEqual(restored.checkpoints["demo-card"]?.cursor, cursor)
        XCTAssertEqual(restored.queue, outbox.queue)
    }
}

extension CoreTests {
    func testSelectionIsPartialAndOnlyIncludesSelectedUSDRecords() async throws {
        let demoLedger = try await demo.snapshot()
        let pair = demoLedger.entries.filter { $0.merchant == "Café Luna" && report.month($0.date) == report.month(now) }
        XCTAssertEqual(pair.count, 2)
        let foreign = Entry(id: "unrelated", account: "unselected", date: now, amount: -500,
                            currency: "EUR", status: .posted, merchant: nil, category: .purchase)
        let selection = Ledger.selected(pair + [foreign])
        XCTAssertEqual(selection.entries, pair)
        XCTAssertEqual(selection.accounts.map(\.id), ["demo-card"])
        XCTAssertNil(selection.accounts.first?.balance)
        XCTAssertEqual(selection.latestEntryDate, pair.first?.date)
        let summary = report.summary(selection, month: now)
        XCTAssertEqual(summary.spending, 25)
        XCTAssertFalse(summary.complete)
        XCTAssertNil(summary.change)
        XCTAssertTrue(Ledger.selected([]).accounts.isEmpty)
    }
}

extension DeliveryTests {
    func testRealDataCannotAuthorizeDelivery() async throws {
        let mock = Mock([204])
        let sync = Delivery(disk: disk, vault: vault, transport: mock)
        defer { sync.disconnect() }
        for source in [SourceKind.selection, .wallet] {
            let selected = Destination(url: destination.url, source: source, scope: scope)
            XCTAssertThrowsError(try sync.approve(selected, token: "fixture"))
        }
        XCTAssertNil(try disk.load())
        XCTAssertTrue(vault.value.isEmpty)
        let requests = await mock.requests
        XCTAssertTrue(requests.isEmpty)
    }
}

extension CoreTests {
    func testBookedDebtAndAvailableAreIndependent() {
        var card = WalletAccount(id: "card", name: "Apple Card", isLiability: true)
        XCTAssertNil(card.displayedAmount)
        let older = now.addingTimeInterval(-60)
        card.observe(Balance(amount: 950, currency: "USD", type: "available", observed: now))
        XCTAssertEqual(card.balanceLabel, "Available balance")
        card.observe(Balance(amount: -50, currency: "USD", type: "booked", observed: older))
        card.observe(Balance(amount: -60, currency: "USD", type: "booked", observed: older.addingTimeInterval(-1)))
        card.observe(Balance(amount: 940, currency: "USD", type: "available", observed: older))
        XCTAssertEqual(card.balanceLabel, "Amount owed")
        XCTAssertEqual(card.displayedAmount, 50)
        XCTAssertEqual(card.balance?.amount, -50)
        XCTAssertEqual(card.available?.amount, 950)
        card.observe(Balance(amount: 25, currency: "USD", type: "booked", observed: now))
        XCTAssertEqual(card.balanceLabel, "Credit balance")
        XCTAssertEqual(card.displayedAmount, 25)
        var cash = WalletAccount(id: "cash", name: "Apple Cash")
        cash.observe(Balance(amount: -12, currency: "USD", type: "booked", observed: older))
        cash.observe(Balance(amount: 80, currency: "GBP", type: "booked", observed: now))
        XCTAssertEqual(cash.displayedAmount, -12)
        XCTAssertEqual(cash.balanceLabel, "Booked balance")
    }

    func testAccountHistoryIsScopedAndDropsRevokedAccounts() async throws {
        var ledger = try await demo.snapshot()
        let month = try XCTUnwrap(report.calendar.dateInterval(of: .month, for: now))
        let all = ledger.activity(for: "demo-card")
        let current = ledger.activity(for: "demo-card", interval: month)
        XCTAssertGreaterThan(all.count, current.count)
        XCTAssertTrue(current.allSatisfy { $0.account == "demo-card" && report.month($0.date) == month.start })
        XCTAssertTrue(current.contains { $0.status == .pending })
        XCTAssertTrue(current.contains { $0.category == .payment })
        XCTAssertEqual(current.map(\.date), current.map(\.date).sorted(by: >))
        let prior = DateInterval(start: report.month(now, offset: -1), end: month.start)
        XCTAssertTrue(ledger.activity(for: "demo-card", interval: prior).allSatisfy { $0.date < month.start })
        ledger.accounts.removeAll { $0.id == "demo-card" }
        XCTAssertTrue(ledger.activity(for: "demo-card").isEmpty)
        XCTAssertFalse(ledger.activity(for: "demo-cash").isEmpty)
    }

    func testReconnectRemembersChoiceWithoutStoringAccounts() throws {
        final class MemoryDefaults: UserDefaults {
            var values = [String: Bool]()
            override func bool(forKey key: String) -> Bool { values[key] ?? false }
            override func set(_ value: Bool, forKey key: String) { values[key] = value }
            override func removeObject(forKey key: String) { values[key] = nil }
        }
        let defaults = MemoryDefaults()
        let choice = WalletConnection(defaults: defaults)
        XCTAssertNil(choice.resume(current: nil, delivery: nil))
        choice.enabled = true
        XCTAssertEqual(defaults.values, ["reconnectWallet": true])
        let relaunched = WalletConnection(defaults: defaults)
        XCTAssertEqual(relaunched.resume(current: nil, delivery: nil), .wallet)
        XCTAssertEqual(relaunched.resume(current: nil, delivery: .demo), .demo)
        XCTAssertNil(relaunched.resume(current: .selection, delivery: nil))
        XCTAssertEqual(relaunched.resume(current: .demo, delivery: nil), .demo)
        relaunched.enabled = false
        XCTAssertNil(choice.resume(current: nil, delivery: nil))
    }
}
