# Bills & Balance MCP

Cloudflare Worker the finance bot calls. Ledger queries use a short-lived user JWT so Postgres row level security applies. The service role key is not used.

## Secrets

```bash
npx wrangler secret put SUPABASE_URL
npx wrangler secret put SUPABASE_ANON_KEY
npx wrangler secret put SUPABASE_JWT_SECRET
```

Copy `.dev.vars.example` to `.dev.vars` for local `wrangler dev`. Do not commit `.dev.vars`.

## Auth

Cursor completes OAuth against `/authorize` and `/token`. The app creates a pairing code; the consent page asks for that code. Tokens are stored as SHA-256 hashes in `oauth_tokens`. Scopes are `ledger:read` and `ledger:write`.

## Deploy

This environment cannot publish the Worker. From a machine signed into Cloudflare:

```bash
npm install
npm test
npx wrangler deploy
```

Point the existing Cursor MCP client at the deployed URL. Existing client ids in `oauth_clients` keep working.
