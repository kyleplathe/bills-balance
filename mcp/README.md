# Bills & Balance MCP

Cloudflare Worker the finance bot calls. An opaque OAuth access token is checked against `oauth_tokens` with `mcp_resolve_token`. Ledger queries then use a short-lived user JWT so Postgres row level security applies. The opaque token is never sent to Supabase as a JWT, and the service role key is not used.

## Secrets

```bash
npx wrangler secret put SUPABASE_URL
npx wrangler secret put SUPABASE_ANON_KEY
npx wrangler secret put SUPABASE_JWT_SECRET
```

Copy `.dev.vars.example` to `.dev.vars` for local `wrangler dev`. Do not commit `.dev.vars`.

## Auth

Every MCP request without a valid access token, including `initialize` and `tools/list`, returns HTTP 401. `WWW-Authenticate` points at `/.well-known/oauth-protected-resource/mcp` and includes `scope`. Clients register at `POST /register`, then complete PKCE at `/authorize` and `/token`. The consent page asks for the pairing code from Manage Accounts → Connect Grok. Hyphens and spaces in the typed code are ignored. Tokens are stored as SHA-256 hashes in `oauth_tokens`. Scopes are `ledger:read` and `ledger:write`.

## Deploy

The live connector is `https://bills-balance-mcp.kyleplathe.workers.dev/mcp`. From a machine signed into Cloudflare:

```bash
npm install
npm test
npx wrangler deploy
```

Apply `supabase/migrations/20261227133100_permanent_bill_deletions.sql` before deploying this Worker. Bill creation, updates, and deletion use its permanent deletion markers and RPCs.

Apply `supabase/migrations/20261213023000_list_accounts_balances.sql` before deploying this Worker. `list_accounts` calls `public.list_accounts`. A Worker deploy without that function returns an error from the tool.

Point the existing Cursor MCP client at the deployed URL. Existing client ids in `oauth_clients` keep working.
