import CryptoKit
import Foundation

typealias Event = [String: String]

struct Batch: Codable, Equatable {
    let schema_version: Int
    let batch_id: String
    let events: [Event]

    init(_ events: [Event], id: String = UUID().uuidString) {
        self.schema_version = 1
        self.batch_id = id
        self.events = events
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static var test: Batch {
        Batch([["op": "transaction.upsert", "account_id": "demo-card", "transaction_id": "demo-42",
                "date": "2026-12-03", "amount": "-12.50", "currency": "USD",
                "status": "posted", "merchant": "Example Cafe"]], id: "demo-batch-001")
    }
}

struct Scope: Codable, Equatable {
    var accounts: Set<String>
    var start: Date
    var end: Date? // nil extends through today for ongoing delivery
    var zone: TimeZone
    var merchant = true
    var category = false
    var balances = false

    var reporting: Reporting { Reporting(zone: zone) }
    var columns: [String] {
        ["account_id", "transaction_id", "date", "amount", "currency", "status"]
        + (merchant ? ["merchant"] : []) + (category ? ["category"] : [])
    }

    func includes(_ entry: Entry, now: Date) -> Bool {
        let calendar = reporting.calendar
        return accounts.contains(entry.account) && entry.status == .posted &&
            calendar.compare(entry.date, to: start, toGranularity: .day) != .orderedAscending &&
            calendar.compare(entry.date, to: end ?? now, toGranularity: .day) != .orderedDescending
    }
}

struct Projection {
    let scope: Scope
    let namespace: String

    func identifier(_ account: String, transaction: String? = nil) -> String {
        let pieces = [namespace, account] + (transaction.map { [$0] } ?? [])
        return SHA256.hash(data: Data(pieces.joined(separator: "\0").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func decimal(_ amount: Decimal) -> String {
        let value = NSDecimalNumber(decimal: amount).stringValue
        let fraction = value.split(separator: ".").last
        if !value.contains(".") { return value + ".00" }
        return fraction?.count == 1 ? value + "0" : value
    }

    func upsert(_ entry: Entry) -> Event {
        var row = ["op": "transaction.upsert", "account_id": identifier(entry.account),
                   "transaction_id": identifier(entry.account, transaction: entry.id),
                   "date": scope.reporting.day(entry.date), "amount": Self.decimal(entry.amount),
                   "currency": entry.currency, "status": entry.status.rawValue]
        if scope.merchant { row["merchant"] = entry.merchant }
        if scope.category { row["category"] = entry.category.rawValue }
        return row
    }

    func deletion(account: String, id: String) -> Event {
        ["op": "transaction.delete", "account_id": identifier(account),
         "transaction_id": identifier(account, transaction: id)]
    }

    func balance(_ account: WalletAccount) -> Event? {
        guard scope.balances, scope.accounts.contains(account.id), let balance = account.balance else { return nil }
        return ["op": "balance.snapshot", "account_id": identifier(account.id),
                "amount": Self.decimal(balance.amount), "currency": balance.currency,
                "balance_type": balance.type, "observed_at": balance.observed.ISO8601Format()]
    }

    func file(_ ledger: Ledger, format: FileFormat) -> Snapshot {
        let rows = ledger.entries.filter { scope.includes($0, now: ledger.refreshed) }
            .sorted { ($0.date, $0.account, $0.id) < ($1.date, $1.account, $1.id) }
            .map(upsert)
        let balances = format == .json ? ledger.accounts.compactMap(balance) : []
        return Snapshot(columns: scope.columns, transactions: rows, balances: balances, format: format)
    }
}

enum FileFormat: String, CaseIterable { case csv, json }

struct Snapshot {
    let columns: [String]
    let transactions: [Event]
    let balances: [Event]
    let format: FileFormat

    func csvRow(_ row: Event) -> String {
        columns.map { key in
            var value = row[key] ?? ""
            if key != "amount" {
                let trimmed = value.drop(while: { $0.isWhitespace || $0.isNewline || $0 == "\u{feff}" })
                if let first = trimmed.first, "=+-@＝＋－＠".contains(first) {
                    value = "'" + value
                } else if let first = value.first, "\t\r\n".contains(first) {
                    value = "'" + value
                }
            }
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: ",")
    }

    func data() throws -> Data {
        switch format {
        case .json:
            return try Batch(transactions + balances).encoded()
        case .csv:
            let lines = [columns.joined(separator: ",")] + transactions.map(csvRow)
            return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
        }
    }
}
