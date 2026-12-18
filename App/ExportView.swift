import SwiftUI
import UniformTypeIdentifiers

struct SelectionForm: View {
    @Environment(Session.self) var session
    @Binding var scope: Scope
    var allowBalances: Bool

    var body: some View {
        Section("Accounts") {
            ForEach(session.ledger.accounts) { account in
                Toggle(account.name, isOn: Binding(get: { scope.accounts.contains(account.id) }, set: {
                    if $0 { scope.accounts.insert(account.id) } else { scope.accounts.remove(account.id) }
                }))
            }
        }
        Section("Reporting period") {
            Picker("Time zone", selection: $scope.zone) {
                ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { id in
                    if let zone = TimeZone(identifier: id) { Text(id).tag(zone) }
                }
            }
            DatePicker("From", selection: $scope.start, in: ...Date(), displayedComponents: .date)
            if let end = Binding($scope.end) {
                DatePicker("Through", selection: end, in: scope.start..., displayedComponents: .date)
            } else { Text("Includes today and future posted transactions.") }
        }.environment(\.timeZone, scope.zone)
        .onChange(of: scope.zone) { old, new in
            // Changing the reporting zone should preserve the days shown on the pickers.
            let before = Reporting(zone: old).calendar
            let after = Reporting(zone: new).calendar
            func move(_ date: Date) -> Date {
                after.date(from: before.dateComponents([.year, .month, .day], from: date)) ?? date
            }
            scope.start = min(move(scope.start), Date())
            scope.end = scope.end.map(move)
        }
        .onChange(of: scope.start) { _, start in
            if let end = scope.end, end < start { scope.end = start }
        }
        Section {
            Toggle("Merchant", isOn: $scope.merchant)
            Toggle("Category", isOn: $scope.category)
            if allowBalances { Toggle("Current balances", isOn: $scope.balances) }
        } header: { Text("Optional fields") } footer: {
            Text("Posted records only, including payments and transfers. Both dates are inclusive. Amounts spent are negative. Balances are available in JSON.")
        }
    }
}

extension Session {
    func defaultScope(ongoing: Bool) -> Scope {
        Scope(accounts: Set(ledger.accounts.map(\.id)), start: reporting.month(Date()),
              end: ongoing ? nil : Date(), zone: zone)
    }
}

struct ExportView: View {
    @Environment(Session.self) var session
    @State private var scope: Scope?
    @State private var format = FileFormat.csv
    @State private var document: ExportDocument?
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        Form {
            Picker("Format", selection: $format) {
                Text("CSV").tag(FileFormat.csv)
                Text("JSON").tag(FileFormat.json)
            }.pickerStyle(.segmented)
            if let scope = Binding($scope) {
                SelectionForm(scope: scope, allowBalances: format == .json)
                let file = Projection(scope: scope.wrappedValue, namespace: "local-files")
                    .file(session.ledger, format: format)
                Section("Preview · \(file.transactions.count) transactions · \(file.balances.count) balances") {
                    let sample = Array(file.transactions.prefix(3)) + file.balances
                    ForEach(sample.indices, id: \.self) { index in
                        let row = sample[index]
                        LabeledContent {
                            Text([row["amount"], row["currency"]].compactMap { $0 }.joined(separator: " "))
                                .monospacedDigit()
                        } label: {
                            Text(row["merchant"] ?? row["category"]?.capitalized ?? row["balance_type"]?.capitalized ?? "Transaction")
                            Text(row["date"] ?? row["observed_at"] ?? "")
                        }
                    }
                    DisclosureGroup("Exact fields and sample rows") {
                        ScrollView(.horizontal) {
                            VStack(alignment: .leading, spacing: 10) {
                                if format == .csv {
                                    Text(file.columns.joined(separator: ",")).bold()
                                    ForEach(file.transactions.prefix(3).indices, id: \.self) { index in
                                        Text(file.csvRow(file.transactions[index]))
                                    }
                                } else {
                                    Text((["op"] + file.columns).joined(separator: ", ")).bold()
                                    ForEach(sample.indices, id: \.self) { index in
                                        Text(jsonRow(sample[index]))
                                    }
                                }
                            }.font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    if file.transactions.isEmpty { Text("No posted transactions in this selection.") }
                }
                Section {
                    Text("Files can sync to iCloud or another provider. Anyone with a copy can read it.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button {
                        do { document = ExportDocument(data: try file.data()); saving = true }
                        catch { message = "Couldn’t prepare the export." }
                    } label: { Label("Save to Files", systemImage: "folder.badge.plus") }
                    .disabled(scope.wrappedValue.accounts.isEmpty)
                    if let message { Text(message) }
                }
            }
        }
        .navigationTitle("Export")
        .onAppear { if scope == nil { scope = session.defaultScope(ongoing: false) } }
        .fileExporter(isPresented: $saving, document: document,
                      contentType: format == .csv ? .commaSeparatedText : .json,
                      defaultFilename: "WalletBridge-\(session.reporting.day(Date()))") { result in
            switch result {
            case .success: message = "Saved to Files."
            case .failure: message = "Export didn’t finish. Check the destination and try again."
            }
            document = nil
        }
    }

    private func jsonRow(_ event: Event) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(event), as: UTF8.self)) ?? ""
    }
}

struct ExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText, .json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
