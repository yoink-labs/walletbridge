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
    var delivery = Delivery(disk: Disk(directory: URL.applicationSupportDirectory
        .appendingPathComponent("Delivery", isDirectory: true)), vault: DeviceVault())

    var source: LedgerSource {
        if mode == .wallet { return WalletSource() }
        return DemoSource(zone: zone)
    }

    var reporting: Reporting { Reporting(zone: zone) }

    var canDeliver: Bool {
        #if LIVE_FINANCEKIT && LIVE_DELIVERY
        true
        #else
        mode == .demo
        #endif
    }

    func open(_ kind: SourceKind, request: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        notice = nil
        let selected: LedgerSource = kind == .demo ? DemoSource(zone: zone) : WalletSource()
        let original = mode
        do {
            if request { try await selected.authorize() }
            let fresh = try await selected.snapshot()
            guard original == mode, !Task.isCancelled else { return }
            if let outbox = delivery.state, !outbox.permits(fresh) || outbox.destination.source != kind {
                delivery.revoke()
                schedule()
            }
            ledger = fresh
            mode = kind
        } catch {
            guard original == mode else { return }
            if error is AccessError && kind == .wallet {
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
        guard let kind = mode ?? delivery.state?.destination.source else { return }
        if mode == nil, let scope = delivery.state?.destination.scope { zone = scope.zone }
        await open(kind)
        if mode == kind { await send(manual: false) }
        else if delivery.state != nil { schedule() }
    }

    func send(manual: Bool) async {
        guard let mode, canDeliver else { return }
        await delivery.run(source: source, kind: mode, manual: manual)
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

    func reset() {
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

    var body: some Scene {
        WindowGroup {
            Group {
                if session.mode == nil {
                    Welcome()
                } else {
                    TabView {
                        NavigationStack { Overview() }.tabItem { Label("Overview", systemImage: "chart.bar.fill") }
                        NavigationStack { ExportView() }.tabItem { Label("Export", systemImage: "square.and.arrow.up") }
                        NavigationStack { Connections() }.tabItem { Label("Connections", systemImage: "link") }
                        NavigationStack { Privacy() }.tabItem { Label("Privacy", systemImage: "lock.shield") }
                    }
                }
            }
            .environment(session)
            .environment(\.timeZone, session.zone)
            .tint(accent)
            .privacySensitive()
            .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
            .onChange(of: phase, initial: true) { _, value in
                if value == .active { Task { await session.refresh() } }
            }
        }
        .backgroundTask(.appRefresh(refreshID)) { await session.refresh() }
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
                Text("Review monthly purchases and refunds. Save a file or send records to a dashboard you control.")
                Label("Balances and transactions stay on this iPhone until you choose to export.", systemImage: "lock.shield")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let notice = session.notice { Text(notice).font(.callout); SettingsLinkView() }
                VStack(spacing: 12) {
                    Button { Task { await session.open(.demo) } } label: {
                        Text("Try the demo").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                    Button { Task { await session.open(.wallet, request: true) } } label: {
                        Text("Connect Wallet").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                }.controlSize(.large).disabled(session.loading)
                Text("The demo uses only synthetic data. Connect Wallet asks Apple for permission to read the accounts you choose.")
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
                Text(session.mode == .demo ? "Synthetic demo · No Wallet data" : "Connected to Wallet")
                Text("Eligible US accounts include Apple Card, Apple Cash and Savings. Apple Card Family participants and Apple Cash Family children are excluded. Other cards, unshared accounts and dates outside your permission may be missing.")
                Text("Change or revoke financial data access in iPhone Settings.")
                SettingsLinkView()
            }
            Section("On this iPhone") {
                Text("We calculate spending locally. No Yoink account, analytics, ads or transaction server. Only approved records go to your destination. Its privacy policy and fees apply.")
                Text("Clearing removes the token, delivery queue, cursors and loaded records. It cannot recall exported files, in-flight requests or delivered data. It leaves Apple’s permission unchanged.")
                Button("Clear local data", role: .destructive) { confirm = true }
            }
        }.navigationTitle("Privacy")
        .confirmationDialog("Clear local data and return to Welcome?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Clear local data", role: .destructive) { session.reset() }
        }
    }
}
