# WalletBridge privacy policy

Effective December 18, 2026 · Yoink Labs

WalletBridge works without a Yoink account. We operate no financial data server and include no advertising, analytics or tracking SDK. We do not sell your data. The demo generates fictional records on your device. It does not read your Wallet.

## What stays on your iPhone

In builds with Wallet support, Apple asks which eligible accounts and dates to share. WalletBridge reads account identifiers and names, balances, transaction identifiers, amounts, currency, status, dates, types and merchant names. It calculates monthly spending and prepares exports locally. The app holds its overview in memory.

An approved connection stores its URL, selected accounts, date range, fields, delivery status, change cursors, previously included identifiers, last selected balance snapshots and queued events in a protected file excluded from backup. Its bearer token lives in this device’s Keychain. After a successful response the app removes the acknowledged batch. Failed batches remain for retry until disconnected or access is revoked.

## When information leaves

- Saving a file gives the selected provider readable copies. Files can sync through iCloud or other services. Anyone who has a copy may read it.
- Sending a test sends one synthetic purchase and the token to the HTTPS destination you entered. The destination may retain the test. Like other internet services it sees connection information, including your IP address.
- Approving a connection stores your choices. Send now delivers selected posted records. Enabling automatic sync also allows delivery on foreground and background refresh. Delivery timing depends on iOS. The destination can retain records and charge fees under its own rules.
- Apple may collect TestFlight diagnostics and feedback under your Apple terms and device settings. Avoid including real financial information in feedback or screenshots.

## Your controls

Pause stops scheduled sends. Disconnect removes the saved connection, token and local queue. You can change or revoke Wallet permissions in iPhone Settings. The app checks on refresh and before delivery. If access is lost, it stops delivery and clears the affected connection. Privacy → Clear local data removes loaded records and delivery data. It does not change your Apple permissions.

An in-flight request may already have reached its destination. Local deletion cannot recall external copies. Delete files from their providers and contact the dashboard operator to delete delivered records. Contact operations@undrift.dev for privacy questions. Please leave financial records and passwords out of messages.
