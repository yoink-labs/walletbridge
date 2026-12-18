import FinanceKit
import FinanceKitUI
import SwiftUI

struct PrivacyPolicyLink: View {
    var body: some View {
        Link("WalletBridge privacy policy", destination: URL(string: "https://github.com/yoink-labs/walletbridge-privacy")!)
    }
}

struct WalletAccess: View {
    @Environment(Session.self) private var session
    @State private var selection = [FinanceKit.Transaction]()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if FinanceStore.isDataAvailable(.financialData) {
                Text("Choose transactions to review spending on this iPhone. We use account and transaction IDs, dates, merchants, amounts, currencies, types and status. Your selection stays in memory and replaces any previous selection.")
                    .font(.subheadline)
                #if LIVE_FINANCEKIT
                if session.mode == nil {
                    Text("Connect Wallet also reads account names and balances and refreshes your authorized accounts when you return.")
                        .font(.subheadline)
                }
                #endif
                PrivacyPolicyLink().font(.subheadline)
                if #available(iOS 18, *) {
                    TransactionPicker(selection: $selection) {
                        Label("Choose Wallet transactions", systemImage: "wallet.bifold")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .onChange(of: selection) { _, chosen in
                        guard !chosen.isEmpty else { return }
                        session.showSelection(chosen.compactMap(WalletSource.entry), selectedCount: chosen.count)
                        selection = []
                    }
                } else {
                    Text("Choosing individual transactions requires iOS 18 or later.").font(.footnote)
                }
                #if LIVE_FINANCEKIT
                if session.mode == nil {
                    Button { Task { await session.open(.wallet, request: true) } } label: {
                        Text("Connect Wallet").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                }
                #endif
            } else {
                Text("Wallet transactions are unavailable here. Use an eligible iPhone with Apple Card, Apple Cash or Savings, or try the demo.")
                    .font(.subheadline).foregroundStyle(.secondary)
                PrivacyPolicyLink()
            }
        }
        .disabled(session.loading)
    }
}
