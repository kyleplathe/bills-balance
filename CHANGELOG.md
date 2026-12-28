# Changelog

## 1.1.0

- Connect Grok from Manage Accounts with a 10-minute pairing code after cloud sync.
- Sample data includes income, recent spending, and upcoming bills so Activity is not empty.
- Onboarding and the App Store listing describe the Grok-friendly checkbook and available balance ahead of bank settlement.

## 1.2.1

- Cloud sync sign-in works again. The public Supabase settings now ship with the project, and a Release build fails if they are missing or invalid.

## 1.2.0

- Account detail keeps the newest month open and collapses older months, so the ledger is not one long scroll.
- Activity Month separates consumer sales tax paid from business sales tax paid, and keeps both behind a collapsed summary. The tax expense report labels its quarterly totals as business sales tax paid.
- Activity Month combines credit cards into one collapsed summary. Expanding a card shows spending and payments, with a short preview and See all for long lists.
- Expanded Activity categories show a short payee preview, then Show more.

- Bills, Balance, and Calendar show the page title in a leading glass pill, so scrolling no longer collapses it into a full-width header bar. The title capsule is 44 points tall, matching the trailing navigation capsule.

- The Balance activity card removes the old full-height background tracks and uses taller bars with the same gradients as Reports.

- Spending chart bars combine similar category colors and use smooth, opaque gradients in a consistent order.

- Spending chart bars use a consistent category color order across time periods. Bitcoin Deflation charts and the Bitcoin share card use the updated card design with orange accents.

- Spending chart bars on Balance and Reports have rounded tops and smooth category gradients that span each individual bar.

- Calendar and Reports use the same compact Personal/Business filter, navy summary cards, backgrounds, and grouped lists as Bills and Balance.
- Sample data now includes personal and business accounts, grouped balances, a year of activity, and recurring household bills so screenshots and Try Sample Data match a full checkbook.
- Sample-data screenshot launches skip the notification permission prompt so the first screen is usable.
- Screenshot launches can sign in to a dedicated cloud account and pull fictional books, leaving personal data untouched.

- Bitcoin Deflation is a black-and-orange Matrix room: animated ₿ rain, a dark hero panel, and an orange chart. The share card keeps the same look, a huge percent, and the Bills & Balance lockup.

- Bills and Balance share a more compact Personal/Business filter, matching summary cards, and grouped lists. Bills uses less space between sections, and Balance has more room inside and between cards.

- Balance removes unused account rows, collapses Property & Loans, and combines sync status and page indicators with section headings. Main tab titles share the toolbar row by default.
- Credit-card utilization on Balance uses only cards with a credit limit above zero, so installment balances without a limit cannot push the percentage over 100%. The chip still shows the total amount owed.
- Installment loan is an account type next to mortgage. Affirm, Cherry, and similar loans sit in Property & Loans, stay out of Current Balance and Credit Cards, and still count in Net Worth.
- Balance splits cash flow from net worth. Current Balance stays spendable cash. Real estate and mortgages sit in Property & Loans. Net Worth is cash + investments + real estate − credit cards owed − mortgage owed.
- Cloud Sync deletes the live row before writing a tombstone, detaches bills and paychecks from a deleted account, and keeps pulling after a failed deletion so one stuck delete cannot wedge Sync Now.
- Cloud Sync sign-in on a blank second device pulls existing books instead of requiring a local upload first. Sync Now stays two-way even when local counts start at 0.
- In-app Forgot password uses a 6-digit email code so recovery stays in the app.
- Bills monthly snapshot keeps the All paid badge still after every bill is paid.
- Optional email sign-in, confirmed local upload, and bidirectional sync for accounts, bills, income, transactions, categories, and import batches. Stale writes refetch. Deletes travel as tombstones.
- Ledger `kind` drives spending. A card purchase plus its checking payment counts once. Transfers count as zero. Refunds net.
- Monthly activity shows each credit card’s spending, payments, and the gap between them.
- Schedule C tax categories, a tax expense report, and CSV export. Meals are 50% deductible.
- Statement import stores merchant and external id, accepts common credit-card columns, and reconciles a statement ending balance.
- Supabase migration for scope, tax, categories, import batches, and the shared report functions.
- MCP worker in `mcp/` that calls Postgres as the signed-in user. Deploy it with Wrangler when you are ready. This change does not publish the Worker.
