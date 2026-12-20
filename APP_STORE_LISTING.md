# App Store listing

Use this in App Store Connect. Host `PRIVACY.md` publicly (this GitHub file is the in-app / Connect URL until you put it on a simple webpage).

**Current binary:** 1.1.0 (10). Previous listing was 1.0.1 (9).

## URLs

- **Privacy Policy:** https://github.com/kyleplathe/bills-balance/blob/main/PRIVACY.md
- **Support:** https://github.com/kyleplathe/bills-balance/issues
- If the GitHub repo is private, publish `PRIVACY.md` on a public page before submit (GitHub Pages or any static host). Apple’s reviewer must be able to open the privacy URL without signing in.

## Name and category

- **Name:** Bills & Balance
- **Subtitle:** Grok-friendly checkbook
- **Category:** Finance (already `public.app-category.finance`)
- **Age rating:** 4+ (no user-generated public content, no gambling)

## Description

Bills & Balance is a checkbook that stays ahead of the bank. See what’s due, what has cleared, and what you can still spend after the bills that have not settled yet.

Use it on its own, with no account. Or sign in, pair Grok, and ask it to manage the books with you: balances, upcoming bills, activity, and the gap between cleared money and what is still waiting to post.

• Recurring bills with reminders and auto-pay
• Several accounts, with cleared and available balances
• A calendar for bills and income
• Activity by week, month, and year
• Optional Face ID lock
• Backup to Files or iCloud Drive when you export
• Optional cloud sync, then a pairing code so Grok can work from the same books

Your data stays on this iPhone or iPad until you sign in or export it.

Grok is a trademark of xAI. Bills & Balance is not affiliated with xAI.

## Keywords (100 character limit)

bills,checkbook,ledger,grok,balance,recurring,calendar,accounts,mcp,reminders

## What’s New (1.0)

First release. A simple checkbook for bills, accounts, a calendar, and optional Face ID — all on your device.

## What’s New (1.0.1)

Activity reports use the system Week / Month / Year picker. Recent transfers show the right direction. Bitcoin Deflation share cards can be saved to Photos, with a dated stamp and quote.

## What’s New (1.1.0)

Connect Grok to the same books you keep on this device. After you sign in and upload, create a pairing code in Manage Accounts. Grok can then check balances, upcoming bills, and available money so you stay ahead of what the bank has not settled yet. Sample data now includes recent spending so Activity has something to show. Cloud sync, card reports, and Schedule C totals are included.

## App Privacy nutrition labels

Data collected by the developer, only if the user signs in to cloud sync:

- Contact Info → Email Address. Linked to the user. Used for App Functionality. Not used for tracking.
- Financial Info → Other Financial Info. Linked to the user. Used for App Functionality. Not used for tracking.

Signed out, the app collects nothing.

Optional third-party: CoinGecko is contacted only after the user adds a Bitcoin digital wallet, for public market prices. That traffic is not linked to an identity in this app.

Connecting Grok sends the already-synced ledger to the assistant the user authorizes with a pairing code. That connection is started by the user.

Tracking: **No**.

## Review notes

This app can be used with no login. On first launch, choose **Try Sample Data** to populate demo checking and savings accounts, bills, income, and recent transactions.

Optional sign-in is in Balance → Manage Accounts → Cloud Sync. Review does not need an account.

Data stays on device (Core Data) until the user signs in. CloudKit is not enabled.

Connect Grok is optional and appears after sign-in and upload. It creates a 10-minute pairing code. Review does not need to connect Grok.

This is a personal checkbook, not a bank, broker, or cryptocurrency wallet. It does not store keys, send or receive Bitcoin, or facilitate crypto transactions. Optional BTC is a local balance the user types in after adding a Digital Wallet set to BTC. Bitcoin Deflation is a historical comparison using public CoinGecko prices. It is hidden until that wallet exists.

Grok is a trademark of xAI. The app is not affiliated with xAI. Grok is an optional assistant the user connects.

Optional Face ID / device passcode lock is in Manage Accounts → Privacy.

Notifications are requested only after the Smart Notifications onboarding page (Start Empty / Try Sample Data), from Manage Bills → Enable Bill Reminders, or when the user first adds a bill. Skip does not show the permission dialog.

## Screenshots

Capture with **Try Sample Data** in light mode. Do not include other apps in the frame.

Required sizes for this binary (iPhone + iPad):

1. **iPhone 6.9"** — 1320×2868 (iPhone 16 Pro Max / 17 Pro Max / 18 Pro Max). 1290×2796 and 1260×2736 are also accepted.
2. **iPad 13"** — 2064×2752 (iPad Pro 13-inch). 2048×2732 is also accepted.

Apple scales the 6.9" set to smaller iPhones. Extra 6.1" / 6.7" sets are optional.

Upload the device mockups in `AppStoreScreenshots/marketing-device/`:

1. `iphone69_01_bills.png` / `ipad13_01_bills.png` — upcoming bills
2. `iphone69_02_balance.png` / `ipad13_02_balance.png` — balances and recent activity
3. `iphone69_03_calendar.png` / `ipad13_03_calendar.png` — month view
4. `iphone69_04_activity.png` / `ipad13_04_activity.png` — Activity
5. `iphone69_05_account.png` / `ipad13_05_account.png` — Household Checking register

Raw simulator captures stay in `AppStoreScreenshots/d8a013f/`. Device plates are in `AppStoreScreenshots/device-plates/`. Rebuild mockups with `python3 scripts/compose_device_frames.py`.

## Age / encryption

- Export compliance: uses only HTTPS (ITSAppUsesNonExemptEncryption = NO). Answer **No** to non-exempt encryption.
