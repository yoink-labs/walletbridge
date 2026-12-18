# WalletBridge privacy policy

Undrift LLC, operating as Yoink Labs · Effective December 18, 2026

WalletBridge helps you review spending on your iPhone. You do not need a Yoink account. We do not receive your Wallet records, operate a financial data server, sell your data, use it for marketing or personalized recommendations, or include advertising, analytics or tracking SDKs.

## Wallet data you choose to share

**Selected transactions.** Where available, Apple's transaction picker lets you choose individual transactions. WalletBridge uses the account and transaction identifiers, transaction and posting dates, amounts, currencies, debit or credit indicators, transaction types, status and merchant names to group the records, calculate monthly purchases less refunds and show items that need review. The picker does not give WalletBridge ongoing access to your accounts or balances.

**Connected accounts.** In builds with Apple approval for ongoing access, Apple asks which eligible accounts and dates you want to share. In addition to the transaction fields above, WalletBridge reads account names, account types, balances, balance types and observation dates to show account totals and spending trends. It monitors changes while you use the app and checks access again when you return. It saves one preference to reconnect on launch. This preference contains no account identifiers or financial records. Privacy → Disconnect Wallet removes the preference and clears loaded records. You can revoke Apple’s permission separately in Settings.

**Local processing.** WalletBridge keeps real financial records in app memory for the current session. It does not save them to an app database, send them to a dashboard, or include them in the demo's exports or delivery queue. Clear them with Privacy → Clear local data or by ending the app process. You can change or revoke ongoing Wallet access in iPhone Settings. Clearing local data does not change your Apple permissions or delete original records in Wallet.

## Demo files and connections

The demo uses fictional data. It does not read Wallet. If you save a demo CSV or JSON file, the selected provider can store or sync that file. If you test a connection, the HTTPS destination receives a fictional purchase, the token you provide and ordinary connection information such as your IP address. The destination's own policies and charges apply.

Approving a demo connection saves the URL, selections, delivery status, change cursors and queued demo events in a protected file excluded from backup. The bearer token is kept in the device-only Keychain. Send now sends demo changes. Automatic sync starts off and can send them during foreground and background refresh. Successful batches are removed after acknowledgment. Pause stops scheduled delivery. Disconnect or Clear local data removes the connection, token and queue. These actions cannot recall files, in-flight requests or previously delivered demo records.

## Other services and contact

Apple may collect TestFlight diagnostics or feedback under your Apple terms and device settings. This policy is hosted by GitHub. When you open it, GitHub receives ordinary web request data under its own privacy policy. WalletBridge does not put financial records in the link.

Contact operations@undrift.dev with privacy questions or requests. Please do not include financial records, passwords, tokens or screenshots of real transactions.
