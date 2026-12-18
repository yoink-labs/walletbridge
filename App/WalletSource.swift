import FinanceKit
import Foundation
import Security

struct WalletSource: LedgerSource {
    private var store: FinanceStore { .shared }

    private func checkAvailability() throws {
        #if LIVE_FINANCEKIT
        guard FinanceStore.isDataAvailable(.financialData) else { throw AccessError.unavailable }
        #else
        throw AccessError.unavailable
        #endif
    }

    func authorize() async throws {
        try checkAvailability()
        guard try await store.requestAuthorization() == .authorized else { throw AccessError.revoked }
    }

    private func accounts() async throws -> [Account] {
        try checkAvailability()
        guard try await store.authorizationStatus() == .authorized else { throw AccessError.revoked }
        return try await store.accounts(query: AccountQuery()).filter {
            $0.currencyCode == "USD" && ["Apple Card", "Apple Cash", "Savings", "Apple Card Savings", "Savings Account"].contains($0.displayName)
        }
    }

    static func entry(_ t: FinanceKit.Transaction) -> Entry? {
        guard t.status != .rejected, t.transactionAmount.currencyCode == "USD" else { return nil }
        let debit = t.creditDebitIndicator == .debit
        let category: Category
        switch t.transactionType {
        case .pointOfSale where debit: category = .purchase
        case .refund where !debit: category = .refund
        case .billPayment, .loan: category = .payment
        case .transfer, .directDeposit, .deposit: category = .transfer
        case .fee, .interest, .dividend, .atm: category = .other
        default: category = .review
        }
        return Entry(id: t.id.uuidString, account: t.accountID.uuidString, date: t.postedDate ?? t.transactionDate,
                     amount: Entry.signed(t.transactionAmount.amount, debit: debit),
                     currency: t.transactionAmount.currencyCode, status: t.status == .booked ? .posted : .pending,
                     merchant: t.merchantName, category: category)
    }

    private func balance(_ value: CurrentBalance) -> Balance? {
        let raw: FinanceKit.Balance
        let type: String
        switch value {
        case .booked(let b), .availableAndBooked(_, let b): raw = b; type = "booked"
        case .available(let b): raw = b; type = "available"
        @unknown default: return nil
        }
        return Balance(amount: Entry.signed(raw.amount.amount, debit: raw.creditDebitIndicator == .debit),
                       currency: raw.amount.currencyCode, type: type, observed: raw.asOfDate)
    }

    func snapshot() async throws -> Ledger {
        do {
            let allowed = try await accounts()
            let ids = Set(allowed.map(\.id))
            var result = Ledger(accounts: allowed.map { WalletAccount(id: $0.id.uuidString, name: $0.displayName) })
            let balances = try await store.accountBalances(query: AccountBalanceQuery())
            for i in result.accounts.indices {
                let id = result.accounts[i].id
                result.accounts[i].balance = balances.filter { $0.accountID.uuidString == id }
                    .compactMap { balance($0.currentBalance) }.max { $0.observed < $1.observed }
            }
            result.entries = try await store.transactions(query: TransactionQuery())
                .filter { ids.contains($0.accountID) }.compactMap(Self.entry)
            return result
        } catch FinanceError.dataRestricted { throw AccessError.revoked }
    }

    func changes(account: String, since cursor: Data?) async throws -> Changes {
        do {
            guard let id = UUID(uuidString: account), try await accounts().contains(where: { $0.id == id })
            else { throw AccessError.revoked }
            let token = try cursor.map { try JSONDecoder().decode(FinanceStore.HistoryToken.self, from: $0) }
            var result = Changes(cursor: cursor)
            var changed = [String: Entry]()
            var removed = Set<String>()
            for try await page in store.transactionHistory(forAccountID: id, since: token, isMonitoring: false) {
                for item in page.inserted + page.updated {
                    let key = item.id.uuidString
                    changed[key] = Self.entry(item)
                    removed.remove(key)
                }
                for key in page.deleted.map(\.uuidString) {
                    changed.removeValue(forKey: key)
                    removed.insert(key)
                }
                result.cursor = try JSONEncoder().encode(page.newToken)
            }
            result.entries = Array(changed.values)
            result.deleted = Array(removed)
            return result
        } catch FinanceError.dataRestricted { throw AccessError.revoked }
        catch let error as FinanceError {
            if #available(iOS 18, *), error == .historyTokenInvalid { throw AccessError.historyReset }
            throw error
        }
    }
}

struct DeviceVault: Vault {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier!,
         kSecAttrAccount as String: "destination"]
    }

    func read() throws -> String {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let value = String(data: data, encoding: .utf8) else { throw Failure.credentials }
        return value
    }

    func write(_ token: String) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.credentials }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
            else { throw Failure.storage }
        } else if status != errSecSuccess { throw Failure.storage }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
    }
}
