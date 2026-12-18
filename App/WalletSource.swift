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
            let name = $0.displayName.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
            return $0.currencyCode == "USD" && ["apple card", "apple cash", "savings", "apple card savings",
                "savings account", "savings with apple card"].contains(name)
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

    private func balance(_ raw: FinanceKit.Balance, type: String) -> Balance {
        Balance(amount: Entry.signed(raw.amount.amount, debit: raw.creditDebitIndicator == .debit),
                currency: raw.amount.currencyCode, type: type, observed: raw.asOfDate)
    }

    func snapshot() async throws -> Ledger {
        do {
            let allowed = try await accounts()
            var accountsByID = [UUID: WalletAccount]()
            for item in allowed {
                var account = WalletAccount(id: item.id.uuidString, name: item.displayName)
                if case .liability = item { account.isLiability = true }
                accountsByID[item.id] = account
            }
            guard !allowed.isEmpty else { return Ledger() }
            for sample in try await store.accountBalances(query: AccountBalanceQuery()) {
                if let booked = sample.booked {
                    accountsByID[sample.accountID]?.observe(balance(booked, type: "booked"))
                }
                if let available = sample.available {
                    accountsByID[sample.accountID]?.observe(balance(available, type: "available"))
                }
            }
            try Task.checkCancellation()
            let transactions = try await store.transactions(query: TransactionQuery())
            // Re-read permissions before publishing. A removed account must disappear immediately.
            let active = Set(try await accounts().map(\.id)).intersection(accountsByID.keys)
            return Ledger(accounts: allowed.filter { active.contains($0.id) }.compactMap { accountsByID[$0.id] },
                          entries: transactions.filter { active.contains($0.accountID) }.compactMap(Self.entry))
        } catch FinanceError.dataRestricted { throw AccessError.revoked }
    }

    #if LIVE_FINANCEKIT
    // Listen only while the app is visible. Coalesce activity and re-read the authorized
    // snapshot instead of persisting history tokens or transaction data.
    func updates(for ids: [UUID]) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                defer { continuation.finish() }
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            for try await _ in store.accountHistory() {
                                try Task.checkCancellation()
                                continuation.yield(())
                            }
                        }
                        for id in ids {
                            group.addTask {
                                for try await _ in store.accountBalanceHistory(forAccountID: id) {
                                    try Task.checkCancellation()
                                    continuation.yield(())
                                }
                            }
                            group.addTask {
                                for try await _ in store.transactionHistory(forAccountID: id) {
                                    try Task.checkCancellation()
                                    continuation.yield(())
                                }
                            }
                        }
                        for try await _ in group {}
                    }
                } catch {
                    if !Task.isCancelled { continuation.yield(()) }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    #endif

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
