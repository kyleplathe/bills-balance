# Changelog

## Unreleased

- Optional email sign-in, confirmed local upload, and bidirectional sync for accounts, bills, income, transactions, categories, and import batches. Stale writes refetch. Deletes travel as tombstones.
- Ledger `kind` drives spending. A card purchase plus its checking payment counts once. Transfers count as zero. Refunds net.
- Monthly activity shows each credit card’s spending, payments, and the gap between them.
- Schedule C tax categories, a tax expense report, and CSV export. Meals are 50% deductible.
- Statement import stores merchant and external id, accepts common credit-card columns, and reconciles a statement ending balance.
- Supabase migration for scope, tax, categories, import batches, and the shared report functions.
- MCP worker in `mcp/` that calls Postgres as the signed-in user. Deploy it with Wrangler when you are ready. This change does not publish the Worker.
