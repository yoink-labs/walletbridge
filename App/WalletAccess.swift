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
                Text("Review spending on this iPhone using account and transaction IDs, dates, merchants, amounts, currencies, types and status. Wallet records stay in memory.")
                    .font(.subheadline)
                #if LIVE_FINANCEKIT
                if session.mode == nil {
                    Text("Connect your Apple Card, Apple Cash or Savings to review balances and transaction history. We also use account names, account types, balance types and update times. This iPhone remembers your choice and checks for updates while you use the app and when you reopen it.")
                        .font(.subheadline)
                }
                #endif
                PrivacyPolicyLink().font(.subheadline)
                #if LIVE_FINANCEKIT
                if session.mode == nil {
                    Button { Task { await session.open(.wallet, request: true) } } label: {
                        Label("Connect Wallet accounts", systemImage: "link").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                    Text("Or share individual transactions once, without connecting accounts.").font(.footnote)
                }
                #endif
                if #available(iOS 18, *) {
                    if session.mode == .selection {
                        Text("Choosing again replaces your current selection.").font(.footnote)
                    }
                    TransactionPicker(selection: $selection) {
                        Label("Choose Wallet transactions", systemImage: "wallet.bifold")
                            .frame(maxWidth: .infinity)
                    }
                    #if LIVE_FINANCEKIT
                    .buttonStyle(.bordered)
                    #else
                    .buttonStyle(.borderedProminent)
                    #endif
                    .onChange(of: selection) { _, chosen in
                        guard !chosen.isEmpty else { return }
                        session.showSelection(chosen.compactMap(WalletSource.entry), selectedCount: chosen.count)
                        selection = []
                    }
                } else {
                    Text("Choosing individual transactions requires iOS 18 or later.").font(.footnote)
                }
            } else {
                Text("Wallet transactions are unavailable here. Use an eligible iPhone with Apple Card, Apple Cash or Savings, or try the demo.")
                    .font(.subheadline).foregroundStyle(.secondary)
                PrivacyPolicyLink()
            }
        }
        .disabled(session.loading)
    }
}
