import SwiftUI
import Charts

extension Decimal {
    var usd: String { formatted(.currency(code: "USD")) }
}

struct Overview: View {
    @Environment(Session.self) var session
    @State private var date = Date()
    var report: Reporting { session.reporting }
    var ledger: Ledger { session.ledger }

    var body: some View {
        let summary = report.summary(ledger, month: date)
        List {
            if session.mode == .wallet { accounts }
            Section {
                HStack {
                    Button { date = report.month(date, offset: -1) } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("Previous month")
                    Spacer()
                    Text(date, format: .dateTime.month(.wide).year()).font(.headline)
                    Spacer()
                    Button { date = report.month(date, offset: 1) } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44)
                    }.accessibilityLabel("Next month").disabled(report.month(date) >= report.month(Date()))
                }.buttonStyle(.borderless).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                NavigationLink {
                    Entries(month: date, review: false)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Purchases less refunds").font(.subheadline)
                        Text(summary.spending.usd).font(.largeTitle.bold()).monospacedDigit()
                        if let change = summary.change {
                            Text(change == 0 ? "Same as last month" :
                                 "\(abs(change).usd) \(change > 0 ? "more" : "less") than last month")
                        } else {
                            Label(summary.complete ? "Prior month incomplete" : "Partial or unverified month", systemImage: "clock")
                        }
                        if !summary.transactions.isEmpty {
                            Chart(summary.transactions) { item in
                                BarMark(x: .value("Day", item.date, unit: .day), y: .value("Spent", -item.amount))
                                    .foregroundStyle(item.amount < 0 ? Color.mint : .white)
                            }
                            .chartXScale(domain: report.month(date)...report.month(date, offset: 1))
                            .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 76)
                            .accessibilityLabel("Daily spending and refunds")
                        }
                        Text("\(summary.transactions.count) included · View transactions").font(.footnote)
                    }.padding(.vertical, 10).foregroundStyle(.white).font(.subheadline)
                }.listRowBackground(Rectangle().fill(pine.gradient))
            } footer: {
                Text("Posted purchases only, less refunds. Payments, transfers, pending charges and uncertain transactions are excluded.")
            }
            if !summary.review.isEmpty {
                NavigationLink {
                    Entries(month: date, review: true)
                } label: {
                    Label("Needs review (\(summary.review.count))", systemImage: "questionmark.circle")
                }
            }
            if session.mode != .wallet { accounts }
            if session.mode == .selection {
                Section("Wallet selection") {
                    Text("Totals reflect only the transactions you chose. Balances and ongoing access are unavailable with this selection.")
                    if let notice = session.notice { Text(notice) }
                    WalletAccess()
                    Button("Clear selection and return to Welcome", role: .destructive) { session.reset() }
                }
            }
            Section("Monthly spending") {
                ForEach(0..<6, id: \.self) { index in
                    let start = report.month(ledger.refreshed, offset: -index)
                    let item = report.summary(ledger, month: start)
                    Button { date = start } label: {
                        LabeledContent {
                            Text(item.spending.usd)
                        } label: {
                            Text(start, format: .dateTime.month(.wide).year())
                            if !item.complete { Text("Partial or unverified") }
                        }
                    }
                }
            }
            Text("Updated \(ledger.refreshed.formatted()) · \(session.zone.identifier)").font(.footnote)
                .foregroundStyle(.secondary).listRowBackground(Color.clear)
        }
        .navigationTitle("Overview")
        .onChange(of: ledger.refreshed, initial: true) { _, _ in
            if session.mode == .selection, let latest = ledger.latestEntryDate { date = latest }
        }
        .toolbar {
            if session.mode == .selection { ToolbarItem(placement: .topBarTrailing) { Text("Selection").foregroundStyle(accent) } }
            if session.mode == .demo {
                ToolbarItem(placement: .topBarTrailing) {
                    if session.delivery.state == nil {
                        Button("Exit demo") { session.reset() }
                    } else {
                        Label("Demo", systemImage: "sparkles").labelStyle(.titleAndIcon).foregroundStyle(accent)
                    }
                }
            }
        }
        .refreshable { await session.refresh() }
    }
    private var accounts: some View {
        Section {
            if ledger.accounts.isEmpty {
                Text("No eligible accounts are shared. Check which accounts and dates you allowed in Settings.")
                SettingsLinkView()
            }
            ForEach(ledger.accounts) { account in
                NavigationLink {
                    AccountActivity(accountID: account.id, month: date)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent {
                            if session.mode == .selection {
                                let month = report.calendar.dateInterval(of: .month, for: date)
                                Text("\(ledger.activity(for: account.id, interval: month).count) selected")
                            } else if let amount = account.displayedAmount {
                                Text(amount.usd).monospacedDigit().foregroundStyle(.primary).bold()
                            }
                        } label: {
                            Label(account.name, systemImage: account.isLiability ? "creditcard" : "banknote")
                        }
                        if session.mode != .selection {
                            BalanceCaption(account: account)
                        }
                    }
                }
            }
        } header: {
            Text(session.mode == .selection ? "Selected accounts" : "Current balances")
        } footer: {
            if session.mode == .wallet {
                if session.monitoringInterrupted {
                    Text("Live updates paused. Pull to refresh or reopen WalletBridge.")
                } else {
                    Text("Checked Wallet at \(ledger.refreshed.formatted(date: .omitted, time: .shortened)). Tap an account for its history.")
                }
            }
        }
    }
}

private struct BalanceCaption: View {
    let account: WalletAccount

    var body: some View {
        Group {
            if let value = account.primaryBalance {
                Text("\(account.balanceLabel) · \(value.observed.formatted(date: .abbreviated, time: .shortened))")
            } else {
                Text("Balance unavailable")
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
}

private struct AccountActivity: View {
    @Environment(Session.self) var session
    let accountID: String
    let month: Date
    @State private var allDates = false
    @State private var search = ""

    var body: some View {
        let ledger = session.ledger
        if let account = ledger.accounts.first(where: { $0.id == accountID }) {
            let interval = session.reporting.calendar.dateInterval(of: .month, for: month)
            let rows = ledger.activity(for: accountID, interval: allDates ? nil : interval).filter {
                search.isEmpty || ($0.merchant ?? "").localizedCaseInsensitiveContains(search)
                    || $0.category.rawValue.localizedCaseInsensitiveContains(search)
            }
            List {
                if session.mode != .selection {
                    Section(session.mode == .demo ? "Demo balance" : "Current balance") {
                        VStack(alignment: .leading, spacing: 6) {
                            if let amount = account.displayedAmount {
                                Text(amount.usd).font(.title.bold()).monospacedDigit()
                            }
                            BalanceCaption(account: account)
                        }
                        if account.balance != nil, let available = account.available {
                            LabeledContent("Available balance", value: available.amount.usd)
                            Text("As of \(available.observed.formatted())").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    Picker("Transaction dates", selection: $allDates) {
                        Text(month, format: .dateTime.month(.abbreviated).year()).tag(false)
                        Text(session.mode == .demo ? "All demo dates" : "All shared dates").tag(true)
                    }.pickerStyle(.segmented)
                    if rows.isEmpty { Text("No matching transactions").foregroundStyle(.secondary) }
                    ForEach(rows) { EntryRow(item: $0) }
                } header: {
                    Text("Transactions (\(rows.count))")
                } footer: {
                    Text("Activity includes pending items, payments and transfers. The spending total counts only posted purchases less refunds.")
                }
            }
            .navigationTitle(account.name)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Merchant or category")
            .refreshable { await session.refresh() }
        } else {
            ContentUnavailableView("Account no longer shared", systemImage: "lock")
        }
    }
}

private struct EntryRow: View {
    @Environment(Session.self) var session
    let item: Entry
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent(item.merchant ?? item.category.rawValue.capitalized, value: item.amount.usd)
            Text("\(session.reporting.day(item.date)) · \(item.category.rawValue) · \(item.status.rawValue)")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct Entries: View {
    @Environment(Session.self) var session
    let month: Date
    let review: Bool

    var body: some View {
        let summary = session.reporting.summary(session.ledger, month: month)
        let rows = review ? summary.review : summary.transactions
        List(rows.sorted { $0.date > $1.date }) { EntryRow(item: $0) }
            .navigationTitle(review ? "Needs review" : "Spending")
            .overlay { if rows.isEmpty { ContentUnavailableView("No transactions", systemImage: "tray") } }
    }
}
