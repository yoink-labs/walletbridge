import SwiftUI

struct Connections: View {
    @Environment(Session.self) var session
    @State private var adding = false
    @State private var disconnect = false
    @State private var token = ""
    @State private var error: String?
    var delivery: Delivery { session.delivery }

    var body: some View {
        List {
            if let state = delivery.state {
                DestinationSummary(destination: state.destination)
                Section("Delivery") {
                    LabeledContent("Last success", value: state.lastSuccess?.formatted() ?? "Never")
                    LabeledContent("Queued batches", value: String(state.queue.count))
                    if let failure = state.failure {
                        Label(failure.message, systemImage: "exclamationmark.triangle")
                        if let retry = state.retryAt {
                            Text("Retry available \(retry.formatted())").font(.footnote)
                        }
                    }
                    if state.failure == .credentials {
                        SecureField("New scoped bearer token", text: $token)
                        Button("Replace token") {
                            do { try delivery.replaceToken(token); token = ""; error = nil; session.schedule() }
                            catch { self.error = "Couldn’t store the token. Check the value and retry." }
                        }.disabled(token.isEmpty)
                    } else {
                        Toggle("Automatic sync", isOn: Binding(get: { state.automatic }, set: {
                            delivery.configure(automatic: $0, paused: state.paused)
                            session.schedule()
                        }))
                        if state.paused {
                            Button("Resume delivery") { delivery.configure(automatic: state.automatic, paused: false); session.schedule() }
                        } else {
                            Button("Pause") { delivery.configure(automatic: state.automatic, paused: true); session.schedule() }
                            TimelineView(.periodic(from: .now, by: 1)) { clock in
                                Button(delivery.busy ? "Sending…" : state.failure == nil ? "Send now" : "Retry") {
                                    Task { await session.send(manual: true) }
                                }.disabled(delivery.busy || (state.retryAt ?? .distantPast) > clock.date)
                            }
                        }
                    }
                    if let error { Text(error) }
                    if let notice = session.notice { Text(notice) }
                    Text("Automatic sync checks on open and when iOS allows background refresh. Timing varies.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Disconnect", role: .destructive) { disconnect = true }
            } else {
                ContentUnavailableView("No connection", systemImage: "link", description: Text(
                    session.canDeliver ? "Send posted records to one HTTPS endpoint you control. Automatic sync starts off." :
                        "Live delivery is unavailable in this build. You can still export a file."))
                if session.canDeliver { Button("Add endpoint") { adding = true } }
            }
            if let failure = delivery.problem { Text(failure.message) }
        }
        .navigationTitle("Connections")
        .sheet(isPresented: $adding) { NavigationStack { AddEndpoint() } }
        .confirmationDialog("Remove the token and queued records? In-flight requests may have arrived.",
                            isPresented: $disconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                delivery.disconnect(); session.schedule(); token = ""; error = nil
            }
        }
    }
}

struct DestinationSummary: View {
    @Environment(Session.self) var session
    let destination: Destination
    var body: some View {
        let scope = destination.scope
        Section("Destination") {
            Text(destination.url.host() ?? "").font(.headline)
            Text(destination.url.absoluteString).font(.footnote).textSelection(.enabled)
            Text(destination.source == .demo ? "Synthetic demo only" : "Real Wallet data").bold()
            ForEach(session.ledger.accounts.filter { scope.accounts.contains($0.id) }) { account in
                Label(account.name, systemImage: "checkmark.circle")
            }
            Text("From \(scope.reporting.day(scope.start)) onward · \(scope.zone.identifier)")
            Text("Posted transactions, updates and explicit deletions")
            Text(scope.columns.joined(separator: ", ")).font(.footnote)
            if scope.balances { Text("Current balances with currency, type and observation time") }
        }
    }
}

struct AddEndpoint: View {
    @Environment(Session.self) var session
    @Environment(\.dismiss) var dismiss
    @State private var address = ""
    @State private var token = ""
    @State private var tested = false
    @State private var working = false
    @State private var error: String?
    @State private var scope: Scope?
    @State private var review: Destination?

    var body: some View {
        Form {
            if let review {
                DestinationSummary(destination: review)
                Text("The destination will keep its own copy. Approval saves these settings. Use Send now or turn on automatic sync to start.")
                Button(review.source == .demo ? "Approve demo connection" : "Approve real data delivery") {
                    do {
                        guard session.mode == review.source, session.canDeliver else { throw Failure.access }
                        try session.delivery.approve(review, token: token)
                        token = ""
                        dismiss()
                    } catch { self.error = Failure.storage.message }
                }
                Button("Edit selection") { self.review = nil }
            } else {
                Section {
                    TextField("https://example.org/wallet/events", text: $address)
                        .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                    SecureField("Scoped bearer token", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if let url = Destination.validate(address) {
                        Text("Test host · \(url.host() ?? "")")
                        Button(working ? "Testing…" : tested ? "Test passed" : "Send synthetic test") {
                            working = true
                            Task {
                                defer { working = false }
                                do { try await session.delivery.test(url: url, token: token); tested = true; error = nil }
                                catch { self.error = ((error as? Failure) ?? .network).message }
                            }
                        }.disabled(working || token.isEmpty || tested)
                    } else if !address.isEmpty { Text("Use HTTPS without credentials, query or fragment.") }
                } footer: {
                    Text("Testing sends one fictional café purchase and your token. Only enter a token for this host. Never use a database administrator key.")
                }.disabled(working)
                if let scope = Binding($scope), let mode = session.mode, tested, let url = Destination.validate(address) {
                    SelectionForm(scope: scope, allowBalances: true)
                    Button("Review connection") {
                        review = Destination(url: url, source: mode, scope: scope.wrappedValue)
                    }.disabled(scope.wrappedValue.accounts.isEmpty)
                }
            }
            if let error { Text(error) }
        }.navigationTitle(review == nil ? "Add endpoint" : "Review")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { scope = session.defaultScope(ongoing: true) }
            .onChange(of: address) { tested = false; error = nil }
            .onChange(of: token) { tested = false; error = nil }
    }
}
