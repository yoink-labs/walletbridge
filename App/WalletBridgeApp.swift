import SwiftUI
import BackgroundTasks

let refreshID = "com.yoinklabs.walletbridge.refresh"
let pine = Color(red: 0.055, green: 0.31, blue: 0.27)
let accent = Color(uiColor: UIColor { trait in
    trait.userInterfaceStyle == .dark ? UIColor(red: 0.44, green: 0.95, blue: 0.73, alpha: 1) :
        UIColor(red: 0.02, green: 0.44, blue: 0.35, alpha: 1)
})

@MainActor @Observable
final class Session {
    var mode: SourceKind?
    var ledger = Ledger()
    var notice: String?
    var loading = false
    var zone = TimeZone.current
    private let connection = WalletConnection()
    private var generation = UUID()
    var monitoringInterrupted = false
    var delivery = Delivery(disk: Disk(directory: URL.applicationSupportDirectory
        .appendingPathComponent("Delivery", isDirectory: true)), vault: DeviceVault())

    var reporting: Reporting { Reporting(zone: zone) }

    var canDeliver: Bool { mode == .demo }

    func showSelection(_ entries: [Entry], selectedCount: Int) {
        guard !loading, delivery.state == nil, mode == nil || mode == .selection else { return }
        let selected = Ledger.selected(entries)
        guard !selected.entries.isEmpty else {
            notice = "No supported transactions selected. Choose USD records that were not rejected."
            return
        }
        notice = selected.entries.count == selectedCount ? nil : "Only USD transactions that were not rejected are shown."
        connection.enabled = false
        ledger = selected
        mode = .selection
    }

    func open(_ kind: SourceKind, request: Bool = false) async {
        guard !loading, kind != .selection else { return }
        let original = generation
        loading = true
        defer { if generation == original { loading = false } }
        notice = nil
        let selected: LedgerSource = kind == .demo ? DemoSource(zone: zone) : WalletSource()
        do {
            if request {
                try await selected.authorize()
                guard generation == original, !Task.isCancelled else { return }
            }
            let fresh = try await selected.snapshot()
            guard original == generation, !Task.isCancelled else { return }
            if let outbox = delivery.state, !outbox.permits(fresh) || outbox.destination.source != kind {
                delivery.revoke()
                schedule()
            }
            connection.enabled = kind == .wallet
            ledger = fresh
            mode = kind
        } catch {
            guard original == generation, !Task.isCancelled else { return }
            if error is AccessError && kind == .wallet {
                if (error as? AccessError) == .revoked { connection.enabled = false }
                if delivery.state?.destination.source == .wallet { delivery.revoke(); schedule() }
                notice = (error as? AccessError) == .unavailable ?
                    "Live Wallet access is unavailable in this build or on this device. Try the synthetic demo." :
                    "Wallet access is off. Review permissions in Settings or try the demo."
            } else {
                notice = "Couldn’t refresh your accounts. Unlock your iPhone and try again."
            }
            ledger = Ledger()
            mode = nil
        }
    }

    func refresh() async {
        guard !loading, let kind = connection.resume(current: mode, delivery: delivery.state?.destination.source) else { return }
        #if !LIVE_FINANCEKIT
        guard kind != .wallet else { return }
        #endif
        if mode == nil, let scope = delivery.state?.destination.scope { zone = scope.zone }
        await open(kind)
        if mode == kind { await send(manual: false) }
        else if delivery.state != nil { schedule() }
    }

    func send(manual: Bool) async {
        guard let mode, canDeliver else { return }
        await delivery.run(source: DemoSource(zone: zone), kind: mode, manual: manual)
        if delivery.problem == .access {
            ledger = Ledger()
            self.mode = nil
            notice = Failure.access.message
        }
        schedule()
    }

    func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshID)
        guard let state = delivery.state, state.automatic, !state.paused, canDeliver else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = state.retryAt ?? Date().addingTimeInterval(3600)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { notice = "Background refresh is unavailable. Reopen WalletBridge to sync." }
    }

    #if LIVE_FINANCEKIT
    func monitor(_ ids: [UUID]) async {
        monitoringInterrupted = false
        for await _ in WalletSource().updates(for: ids) {
            do {
                try await Task.sleep(for: .milliseconds(400))
                while loading { try await Task.sleep(for: .milliseconds(100)) }
            } catch { return }
            guard !Task.isCancelled, mode == .wallet else { return }
            await refresh()
        }
        if !Task.isCancelled && mode == .wallet { monitoringInterrupted = true }
    }
    #endif

    func cancelLoad() {
        generation = UUID()
        loading = false
    }

    func reset() {
        cancelLoad()
        connection.enabled = false
        monitoringInterrupted = false
        delivery.disconnect()
        schedule()
        mode = nil
        ledger = Ledger()
        zone = .current
        notice = delivery.problem?.message
    }
}

@main
struct WalletBridgeApp: App {
    @State private var session = Session()
    @Environment(\.scenePhase) private var phase

    private var monitoredAccounts: [UUID]? {
        guard phase == .active, session.mode == .wallet else { return nil }
        return session.ledger.accounts.compactMap { UUID(uuidString: $0.id) }.sorted { $0.uuidString < $1.uuidString }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if session.mode == nil {
                    Welcome()
                } else {
                    TabView {
                        NavigationStack { Overview() }.tabItem { Label("Overview", systemImage: "chart.bar.fill") }
                        if session.mode == .demo {
                            NavigationStack { ExportView() }.tabItem { Label("Export", systemImage: "square.and.arrow.up") }
                            NavigationStack { Connections() }.tabItem { Label("Connections", systemImage: "link") }
                        }
                        NavigationStack { Privacy() }.tabItem { Label("Privacy", systemImage: "lock.shield") }
                    }
                    .id(session.mode)
                }
            }
            .environment(session)
            .environment(\.timeZone, session.zone)
            .tint(accent)
            .privacySensitive()
            .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
            #if LIVE_FINANCEKIT
            .task(id: monitoredAccounts) {
                if let ids = monitoredAccounts { await session.monitor(ids) }
            }
            #endif
            .onChange(of: phase, initial: true) { _, value in
                if value == .active { Task { await session.refresh() } }
            }
        }
        .backgroundTask(.appRefresh(refreshID)) {
            if await session.delivery.state?.destination.source == .demo { await session.refresh() }
        }
    }
}

struct Welcome: View {
    @Environment(Session.self) var session

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 10) {
                    Image(systemName: "wallet.bifold.fill").font(.title2)
                    Text("WalletBridge").font(.title3.bold())
                }.foregroundStyle(accent)
                ZStack {
                    ForEach(0..<3) { i in
                        RoundedRectangle(cornerRadius: 22)
                            .fill([Color.teal, Color.mint, pine][i].gradient)
                            .frame(width: 216, height: 134)
                            .overlay {
                                if i == 2 {
                                    HStack(alignment: .bottom, spacing: 8) {
                                        ForEach([30, 48, 37, 65, 80], id: \.self) { h in
                                            Capsule().fill(.mint).frame(width: 12, height: CGFloat(h))
                                        }
                                        Image(systemName: "arrow.up.right").font(.largeTitle.bold()).foregroundStyle(.white).padding(.leading)
                                    }
                                }
                            }
                            .rotationEffect(.degrees(Double(i - 2) * 11))
                            .offset(x: CGFloat(i - 1) * 16, y: CGFloat(i - 1) * 16)
                    }
                }.frame(maxWidth: .infinity).frame(height: 220).accessibilityHidden(true)
                Text("Your spending,\nyour records.").font(.largeTitle.bold())
                Text("Review monthly purchases and refunds. Real Wallet data stays on this iPhone.")
                if session.loading {
                    HStack {
                        ProgressView()
                        Text("Updating accounts…")
                        Spacer()
                        Button("Cancel") { session.cancelLoad() }
                    }
                }
                if let notice = session.notice { Text(notice).font(.callout); SettingsLinkView() }
                if session.delivery.state == nil {
                    WalletAccess().controlSize(.large)
                }
                Button { Task { await session.open(.demo) } } label: {
                    Text("Try the demo").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered).controlSize(.large).disabled(session.loading)
                Text("Explore file exports and dashboard delivery with fictional records in the demo.")
                    .font(.footnote).foregroundStyle(.secondary)
                if session.delivery.state != nil || session.delivery.problem == .storage {
                    Button("Clear local data", role: .destructive) { session.reset() }
                }
            }.padding(26)
        }
    }
}

struct SettingsLinkView: View {
    var body: some View { Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!) }
}

struct Privacy: View {
    @Environment(Session.self) var session
    @State private var confirm = false
    var body: some View {
        List {
            Section("Wallet access") {
                if session.mode == .selection {
                    Text("Only the transactions you selected are in memory. There is no ongoing account access.")
                } else {
                    Text(session.mode == .demo ? "Synthetic demo · No Wallet data" : "Connected to Wallet")
                }
                PrivacyPolicyLink()
                Text("Eligible US accounts include Apple Card, Apple Cash and Savings. Apple Card Family participants and Apple Cash Family children are excluded. Other cards, unshared accounts and dates outside your permission may be missing.")
                Text("Change or revoke financial data access in iPhone Settings.")
                SettingsLinkView()
            }
            Section("On this iPhone") {
                Text("We calculate spending locally. No Yoink account, analytics, ads or transaction server. Only demo records can be exported or sent to a destination. Its privacy policy and fees apply.")
                if session.mode == .wallet {
                    Text("WalletBridge remembers only that you turned on reconnect. Disconnect to stop refreshing and clear loaded records. To revoke access with Apple, use Settings.")
                    Button("Disconnect Wallet", role: .destructive) { session.reset() }
                }
                Text("Clearing removes the token, delivery queue, cursors and loaded records. It cannot recall exported files, in-flight requests or delivered data. It leaves Apple’s permission unchanged.")
                Button("Clear local data", role: .destructive) { confirm = true }
            }
        }.navigationTitle("Privacy")
        .confirmationDialog("Clear local data and return to Welcome?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Clear local data", role: .destructive) { session.reset() }
        }
    }
}
