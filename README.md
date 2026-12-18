# WalletBridge

Review monthly spending on iPhone, save CSV or JSON to Files and optionally deliver records to one HTTPS endpoint you control. Free, MIT-licensed, no login, ads, analytics or Yoink transaction service.

[Release tracker](https://github.com/yoink-labs/walletbridge/issues/1) · [Privacy](docs/privacy.md) · [Security](SECURITY.md) · [Batch schema](docs/batch.schema.json)

## Try it

Open `WalletBridge.xcodeproj` in Xcode 26, choose the WalletBridge scheme and an iPhone simulator with iOS 17.4 or later. Run and select **Try the demo**. No signing team or entitlement is needed for the simulator. The checked-in project is generated from `project.yml`. After adding files, regenerate with `xcodegen generate` (tested with XcodeGen 2.46).

1. Switch to the previous month in Overview for a complete comparison. Tap spending, a balance or Needs review to inspect records.
2. Choose accounts, dates and a reporting time zone in Export. Expand the exact sample rows and save a file. JSON optionally includes current balance observations. CSV always has one row per posted transaction.
3. To try delivery, configure a dedicated HTTPS receiver and a scoped write token. Test with a fictional café purchase, review the destination, accounts and fields, then approve. **Send now** sends changes. Automatic sync starts off. Disconnect before changing destinations or scope.
4. Privacy → Clear local data returns to Welcome. Copies already saved or sent remain at the destination.

The default binary is a synthetic demo. Connect Wallet explains unavailable access and links to Settings. Demo approvals cannot authorize live records. The app supports one destination, one device and posted records. Pending synchronization, vendor connectors and statement import are outside this version.

## Local checks

Run on macOS with Swift 5.10 or newer and Python 3.9 or newer. There are no third-party runtime dependencies.

```sh
swift test
python3 -m unittest discover -s Receiver -v
python3 Receiver/receiver.py Fixtures/demo.json
python3 Receiver/receiver.py Fixtures/demo.csv
```

The last two commands import into a local wallet.sqlite in the current directory. Use separate databases for demos and production. Regenerate only synthetic fixtures with `FIXTURE_OUTPUT="$PWD/Fixtures" swift test`. Fixtures use December 18, 2026 UTC. The sample contains 15 posted rows, 12 purchases/refunds with net spending of $688.29, one uncertain record, one payment and one transfer. The extra pending charge stays out. JSON includes three optional balance observations. Identical Café Luna purchases have distinct IDs.

## Accounting and interchange

- Use Gregorian calendar days in the selected zone, including both boundaries. Files default to the current month through today. A connection includes records from its start day onward. Current balances are independent of the transaction period.
- FinanceKit supplies positive magnitudes. Debit 12.50 maps to "-12.50" and credit 12.50 to "12.50" for both asset and liability accounts. A negative booked card balance denotes debt. Prefer booked over available balances and posted date over transaction date. Values use account currency, never the foreign purchase amount. This version filters to eligible US account names and USD. Validate the name allowlist with real accounts before enabling live builds.
- Only booked point-of-sale debits and refund credits contribute to spending. Payments, transfers, fees and pending entries are excluded. Unknown or inconsistent types appear under Needs review. Reports hide comparisons unless both months have verified coverage. FinanceKit sharing limits can be unknown, so live coverage is conservatively marked unverified. Verify totals against statements.
- CSV uses UTF-8, CRLF, quoted values and doubled quotes. Potential spreadsheet formulas in text receive a leading apostrophe. JSON preserves original text. Decimal strings retain precision. To reconcile an export, enable Category and negate the signed sum for purchase and refund rows. All posted categories are exported by default.
- Both JSON and HTTP use the [v1 envelope](docs/batch.schema.json). See [test request](Fixtures/test.json) and [full snapshot](Fixtures/demo.json). File IDs use a local namespace. Delivery IDs hash the source, exact destination URL, account ID and where applicable transaction ID. Changing the URL changes IDs. Do not combine file and webhook imports as if they shared a namespace.

## Reference receiver

Run `python3 Receiver/receiver.py` with a dedicated high-entropy WALLET_TOKEN set by your secret manager. Put a trusted TLS reverse proxy in front of 127.0.0.1:8080. Forward POST /wallet/events directly with Authorization, Idempotency-Key and Content-Type headers intact. Disable request logging and redirects. Limit request size and duration. Protect the SQLite file and backups. This single-user sample needs a separate database and token per destination. Never embed an administrator key.

The receiver requires a Bearer token, application/json and a key equal to batch_id. A SQLite transaction inserts the batch ID and upserts by account and transaction ID, applies explicit deletes, or stores balance observations. It returns 204 after commit. Replay succeeds without applying events again, even after a lost acknowledgment. Absence from a snapshot never implies deletion. Importing CSV retains its protective apostrophes.

The app uses a single protected outbox, commits each account cursor with batches of up to 100 events and drops each acknowledged payload. Only explicitly deleted previously scoped IDs get deletion events. One request runs at a time. Retried batches keep their IDs and bytes. Timeouts, 408, 429 and server failures use jittered exponential backoff capped at one hour, extended by Retry-After. Manual mode requires a retry tap. 401/403 require token replacement. Other permanent errors pause for correction. Background App Refresh is opportunistic. Opening the app checks access and reconciles automatic delivery.

## Live release gates

Use a paid organization team and a unique shipping bundle ID. The account holder must request Apple's [managed FinanceKit entitlement](https://developer.apple.com/financekit/) and configure provisioning. Independent forks require their own approval. For a provisioned build, add the Boolean [FinanceKit entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.financekit) to the target and define LIVE_FINANCEKIT. The usage string is in Info.plist. Keep LIVE_DELIVERY off until Apple's applicable agreements and review requirements allow user-directed HTTPS and automatic exports. Verify file export permissions before distributing a live build.

Plan US iPhone distribution in Finance. Demonstrate the spending analysis and disclose each export mode in review. On a real phone check eligibility, complete statement reconciliation, partial ranges, revoked access while offline, restart during backfill, background scheduling and deletion. Do not commit financial records, credentials, signing keys or profiles. TestFlight distribution is separate from public App Store review.
