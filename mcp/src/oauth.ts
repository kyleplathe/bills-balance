import type { Env } from "./env"
import { anonRpc } from "./supabase"

function page(title: string, body: string): Response {
  return new Response(`<!doctype html><html><head><meta charset="utf-8"><title>${title}</title></head><body><main>${body}</main></body></html>`, {
    headers: { "content-type": "text/html; charset=utf-8" },
  })
}

export function metadata(origin: string): Record<string, unknown> {
  return {
    issuer: origin,
    authorization_endpoint: `${origin}/authorize`,
    token_endpoint: `${origin}/token`,
    response_types_supported: ["code"],
    grant_types_supported: ["authorization_code", "refresh_token"],
    code_challenge_methods_supported: ["S256"],
    scopes_supported: ["ledger:read", "ledger:write"],
  }
}

export async function authorize(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url)
  if (request.method === "GET") {
    const clientId = url.searchParams.get("client_id") ?? ""
    const redirectUri = url.searchParams.get("redirect_uri") ?? ""
    const challenge = url.searchParams.get("code_challenge") ?? ""
    const state = url.searchParams.get("state") ?? ""
    const scope = url.searchParams.get("scope") ?? "ledger:read ledger:write"
    return page(
      "Connect Bills & Balance",
      `<h1>Connect Bills &amp; Balance</h1><p>Enter the pairing code from the app.</p>
       <form method="post">
         <input type="hidden" name="client_id" value="${escapeHtml(clientId)}"/>
         <input type="hidden" name="redirect_uri" value="${escapeHtml(redirectUri)}"/>
         <input type="hidden" name="code_challenge" value="${escapeHtml(challenge)}"/>
         <input type="hidden" name="state" value="${escapeHtml(state)}"/>
         <input type="hidden" name="scope" value="${escapeHtml(scope)}"/>
         <label>Pairing code <input name="pair_code" required autocomplete="one-time-code"/></label>
         <button type="submit">Connect</button>
       </form>`
    )
  }

  const form = await request.formData()
  const scopes = String(form.get("scope") ?? "")
    .split(/\s+/)
    .filter((scope) => scope === "ledger:read" || scope === "ledger:write")
  const code = await anonRpc<string>(env, "mcp_consume_pair_code", {
    p_code: String(form.get("pair_code") ?? ""),
    p_client_id: String(form.get("client_id") ?? ""),
    p_redirect_uri: String(form.get("redirect_uri") ?? ""),
    p_code_challenge: String(form.get("code_challenge") ?? ""),
    p_scopes: scopes.length ? scopes : ["ledger:read", "ledger:write"],
  })
  const redirect = new URL(String(form.get("redirect_uri") ?? ""))
  redirect.searchParams.set("code", code)
  const state = String(form.get("state") ?? "")
  if (state) redirect.searchParams.set("state", state)
  return Response.redirect(redirect.toString(), 302)
}

export async function token(request: Request, env: Env): Promise<Response> {
  const form = await request.formData()
  const grant = String(form.get("grant_type") ?? "")
  const clientId = String(form.get("client_id") ?? "")
  const body =
    grant === "refresh_token"
      ? await anonRpc<Record<string, unknown>>(env, "mcp_refresh_token", {
          p_refresh_token: String(form.get("refresh_token") ?? ""),
          p_client_id: clientId,
        })
      : await anonRpc<Record<string, unknown>>(env, "mcp_exchange_code", {
          p_code: String(form.get("code") ?? ""),
          p_client_id: clientId,
          p_redirect_uri: String(form.get("redirect_uri") ?? ""),
          p_code_verifier: String(form.get("code_verifier") ?? ""),
        })
  return Response.json(body)
}

function escapeHtml(value: string): string {
  return value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;")
}
