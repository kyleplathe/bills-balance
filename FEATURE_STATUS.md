# Feature Implementation Status

Updated December 18, 2026.

## Implemented

- Recurring bills with duplicate guards (in-memory pending keys + name/date/amount)
- Auto-pay with skip windows during import and newly created bills
- Multi-account ledger, reconcile, transfers
- Account JSON backup import/export from Manage Accounts
- Statement CSV import from the account screen, including Strike bill-pay CSV
- **Available balance** (projected) on Balance and Account detail, with a local 14/30/60/90-day window
- Relative dates (Today / Yesterday / Tomorrow) on ledger rows
- BTC display format and starting-balance input stay in sync in Account Editor; Bitcoin UI stays hidden until a BTC digital wallet exists
- Custom categories via `CategoryManager` / `CategoryPicker`
- Activity reports (week / month / year) with `CategoryManager` injected so the sheet does not crash
- On-device Core Data; optional email sign-in and two-way Supabase sync, including pull-first on a blank device; optional Face ID lock; user-initiated Files / iCloud Drive export
- Personal / business scope, per-card monthly spending versus payments, and a Schedule C tax expense report with CSV export
- Statement import keeps `externalId` and `merchantName`, and shows a reconciliation delta when a statement ending balance is set
- Onboarding: Start Empty vs Try Sample Data, including recent spending so Activity is populated
- Connect Grok: pairing code in Manage Accounts after sign-in and the first sync
- Privacy policy and support links in Manage Accounts

## Intentionally parked

- CloudKit auto-sync (`cloudKitContainerOptions` stays nil; entitlements have no iCloud)
- The older bills-only Supabase WIP in `Parked/SupabaseWIP/` is not in the target. Sync lives in `CloudSync.swift`.
- Automatic bank feeds. Plaid is a column and a source value. Import remains CSV/JSON and manual entry.
- The MCP worker is live at `https://bills-balance-mcp.kyleplathe.workers.dev/mcp`. Pairing-code hyphen handling still needs a Worker redeploy if that change is not already published.
- Statement import rewrite

## Tests

See `BillsAndBalanceTests/MoneyLogicTests.swift` for recurrence, duplicates, CSV parsing, fee parsing, balance math, notification schedule dates, and an in-memory Core Data recurrence test.
