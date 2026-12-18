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
                    Entries(title: "Spending", rows: summary.transactions)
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
                    Entries(title: "Needs review", rows: summary.review)
                } label: {
                    Label("Needs review (\(summary.review.count))", systemImage: "questionmark.circle")
                }
            }
            Section(session.mode == .selection ? "Selected accounts" : "Account balances") {
                if ledger.accounts.isEmpty { Text("No eligible shared accounts. Check Privacy for eligibility and Settings.") }
                ForEach(ledger.accounts) { account in
                    NavigationLink {
                        Entries(title: account.name, rows: ledger.entries.filter {
                            $0.account == account.id && report.month($0.date) == report.month(date)
                        })
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            LabeledContent {
                                if session.mode == .selection {
                                    let count = ledger.entries.filter { $0.account == account.id && report.month($0.date) == report.month(date) }.count
                                    Text("\(count) selected")
                                } else {
                                    Text(account.balance?.amount.usd ?? "Unavailable").monospacedDigit()
                                }
                            } label: {
                                Label(account.name, systemImage: account.name == "Apple Card" ? "creditcard" : "banknote")
                            }
                            if let balance = account.balance {
                                Text("\(balance.type.capitalized) · \(balance.observed.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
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
}

struct Entries: View {
    @Environment(Session.self) var session
    let title: String
    let rows: [Entry]

    var body: some View {
        List(rows.sorted { $0.date > $1.date }) { item in
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent(item.merchant ?? item.category.rawValue.capitalized, value: item.amount.usd)
                Text("\(session.reporting.day(item.date)) · \(item.category.rawValue) · \(item.status.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.navigationTitle(title)
            .overlay { if rows.isEmpty { ContentUnavailableView("No transactions", systemImage: "tray") } }
    }
}
