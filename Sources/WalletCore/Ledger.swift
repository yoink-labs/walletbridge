import Foundation

enum SourceKind: String, Codable { case demo, wallet, selection }
enum AccessError: Error { case unavailable, revoked, historyReset }
enum Category: String, Codable { case purchase, refund, payment, transfer, other, review }
enum Status: String, Codable { case posted, pending }

struct Entry: Identifiable, Equatable {
    let id: String
    let account: String
    let date: Date
    let amount: Decimal
    let currency: String
    let status: Status
    let merchant: String?
    let category: Category

    static func signed(_ magnitude: Decimal, debit: Bool) -> Decimal {
        debit ? -abs(magnitude) : abs(magnitude)
    }
}

struct Balance {
    let amount: Decimal
    let currency: String
    let type: String
    let observed: Date
}

struct WalletAccount: Identifiable {
    let id: String
    let name: String
    var balance: Balance?
    var available: Balance?
    var isLiability = false

    // Keep booked and available observations separate. Available credit isn't a debt.
    mutating func observe(_ value: Balance) {
        guard value.currency == "USD" else { return }
        if value.type == "available" {
            if available.map({ value.observed > $0.observed }) ?? true { available = value }
        } else if value.type == "booked", balance.map({ value.observed > $0.observed }) ?? true {
            balance = value
        }
    }

    var primaryBalance: Balance? { balance ?? available }

    var balanceLabel: String {
        if let balance {
            if isLiability { return balance.amount > 0 ? "Credit balance" : "Amount owed" }
            return "Booked balance"
        }
        return available == nil ? "Balance unavailable" : "Available balance"
    }

    var displayedAmount: Decimal? {
        if isLiability, let balance { return abs(balance.amount) }
        return primaryBalance?.amount
    }
}

struct Ledger {
    var accounts: [WalletAccount] = []
    var entries: [Entry] = []
    // nil means the beginning of shared history cannot be verified.
    var completeFrom: Date?
    var refreshed = Date()

    // The system picker returns transactions without account names or balances.
    static func selected(_ entries: [Entry]) -> Ledger {
        let rows = entries.filter { $0.currency == "USD" }
        let ids = Set(rows.map(\.account)).sorted()
        let accounts = ids.enumerated().map { index, id in
            WalletAccount(id: id, name: "Wallet account \(index + 1)")
        }
        return Ledger(accounts: accounts, entries: rows)
    }

    var latestEntryDate: Date? { entries.map(\.date).max() }

    func activity(for accountID: String, interval: DateInterval? = nil) -> [Entry] {
        guard accounts.contains(where: { $0.id == accountID }) else { return [] }
        return entries.filter { row in
            row.account == accountID && (interval.map { row.date >= $0.start && row.date < $0.end } ?? true)
        }.sorted { $0.date > $1.date }
    }

}

struct Changes {
    var cursor: Data?
    var entries: [Entry] = []
    var deleted: [String] = []
}

protocol LedgerSource {
    func authorize() async throws
    func snapshot() async throws -> Ledger
    func changes(account: String, since cursor: Data?) async throws -> Changes
}

struct Reporting {
    let calendar: Calendar

    init(zone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.calendar = calendar
    }

    func day(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    func month(_ date: Date, offset: Int = 0) -> Date {
        let start = calendar.dateInterval(of: .month, for: date)!.start
        return calendar.date(byAdding: .month, value: offset, to: start)!
    }

    func summary(_ ledger: Ledger, month date: Date) -> Summary {
        let start = month(date)
        let end = month(start, offset: 1)
        let previous = month(start, offset: -1)
        let posted = ledger.entries.filter { $0.status == .posted && $0.date >= previous && $0.date < end }
        let relevant = posted.filter { $0.category == .purchase || $0.category == .refund }
        let current = relevant.filter { $0.date >= start }
        let review = posted.filter { $0.date >= start && $0.category == .review }
        let net = -current.reduce(Decimal.zero) { $0 + $1.amount }
        let complete = end <= ledger.refreshed && ledger.completeFrom.map { $0 <= start } == true
        let compare = complete && ledger.completeFrom.map { $0 <= previous } == true
        let prior = -relevant.filter { $0.date < start }.reduce(Decimal.zero) { $0 + $1.amount }
        return Summary(spending: net, transactions: current, review: review,
                       complete: complete, change: compare ? net - prior : nil)
    }
}

struct Summary {
    let spending: Decimal
    let transactions: [Entry]
    let review: [Entry]
    let complete: Bool
    let change: Decimal?
}

// Relative months keep the demo useful year-round. No Wallet calls are made.
struct DemoSource: LedgerSource {
    var now = Date()
    var zone = TimeZone.current

    func authorize() async throws {}

    func snapshot() async throws -> Ledger {
        let report = Reporting(zone: zone)
        let start = report.month(now, offset: -5)
        var ledger = Ledger(completeFrom: start, refreshed: now)
        let card = "demo-card", cash = "demo-cash", savings = "demo-savings"
        for (id, name, cents) in [(card, "Apple Card", -83741), (cash, "Apple Cash", 12480), (savings, "Savings", 425000)] {
            ledger.accounts.append(.init(id: id, name: name, balance: .init(
                amount: Decimal(cents) / 100, currency: "USD", type: "booked", observed: now), isLiability: id == card))
        }
        for offset in -5...0 {
            let month = report.month(now, offset: offset)
            var rows: [(Int, String, Int, Category, String, Status)] = [
                (1, "Market Street Grocer", -8764 + offset * 247, .purchase, card, .posted),
                (2, "Metro Transit", -325, .purchase, cash, .posted),
                (3, "Café Luna", -1250, .purchase, card, .posted),
                (3, "Café Luna", -1250, .purchase, card, .posted),
                (4, "Card payment", 55000, .payment, card, .posted),
                (5, "Savings transfer", 15000, .transfer, savings, .posted),
                (6, "North & Pine", -18400 - offset * 1542, .purchase, card, .posted),
                (7, "North & Pine", 4200, .refund, card, .posted),
                (8, "Paper, Ink & \"More\"", -2915, .purchase, cash, .posted),
                (9, "=Unrecognized", -1999, .review, card, .posted),
                (10, "Little Tokyo • 麺", -4372, .purchase, card, .posted),
                (12, "Bright Electric", -13604 + offset * 730, .purchase, card, .posted),
                (14, "Harbor Cinema", -2400, .purchase, cash, .posted),
                (16, "Bicycle Workshop", -11625, .purchase, card, .posted),
                (18, "Westside Market", -8124, .purchase, card, .posted),
                (21, "Corner Books", -3600, .purchase, card, .posted),
                (24, "Oak Hardware", -12300, .purchase, card, .posted),
                (28, "Alpine Rail", -9100 + offset * 1628, .purchase, card, .posted)
            ]
            if offset == 0 { rows.append((1, "City Parking", -800, .purchase, card, .pending)) }
            for (serial, row) in rows.enumerated() {
                let (day, name, cents, category, account, status) = row
                let date = report.calendar.date(byAdding: .day, value: day - 1, to: month)!
                guard date <= now else { continue }
                ledger.entries.append(Entry(id: "\(report.day(month))-\(serial + 1)", account: account,
                    date: date, amount: Decimal(cents) / 100, currency: "USD", status: status,
                    merchant: name, category: category))
            }
        }
        return ledger
    }

    func changes(account: String, since cursor: Data?) async throws -> Changes {
        let rows = try await snapshot().entries.filter { $0.account == account }
        let known = try cursor.map { try JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
        let ids = Set(rows.map(\.id))
        return Changes(cursor: try JSONEncoder().encode(ids), entries: rows.filter { !known.contains($0.id) })
    }
}

// Only the reconnect preference survives a relaunch. Apple owns the authorization.
struct WalletConnection {
    var defaults: UserDefaults = .standard
    private let key = "reconnectWallet"

    var enabled: Bool {
        get { defaults.bool(forKey: key) }
        nonmutating set {
            if newValue { defaults.set(true, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
    }

    func resume(current: SourceKind?, delivery: SourceKind?) -> SourceKind? {
        if let current { return current == .selection ? nil : current }
        if delivery == .demo { return .demo }
        return enabled ? .wallet : nil
    }
}
