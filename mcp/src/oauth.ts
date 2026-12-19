import type { Env } from "./env"
import { anonRpc } from "./supabase"

function page(title: string, body: string): Response {
  return new Response(`<!doctype html><html><head><meta charset="utf-8"><title>${title}</title></head><body><main>${body}</main></body></html>`, {
    headers: { "content-type": "text/html; charset=utf-8" },
  })
}

export const supportedScopes = ["ledger:read", "ledger:write"]

export function normalizePairCode(raw: string): string {
  return raw.toUpperCase().replace(/[^A-Z0-9]/g, "")
}

export function metadata(origin: string): Record<string, unknown> {
  return {
    issuer: origin,
    authorization_endpoint: `${origin}/authorize`,
    token_endpoint: `${origin}/token`,
    registration_endpoint: `${origin}/register`,
    response_types_supported: ["code"],
    grant_types_supported: ["authorization_code", "refresh_token"],
    code_challenge_methods_supported: ["S256"],
    token_endpoint_auth_methods_supported: ["none"],
    scopes_supported: supportedScopes,
  }
}

export function challengeHeader(origin: string, invalidToken: boolean): string {
  const parts = [`Bearer realm="bills-balance"`]
  if (invalidToken) {
    parts.push(`error="invalid_token"`, `error_description="The access token is invalid or expired"`)
  }
  parts.push(
    `resource_metadata="${origin}/.well-known/oauth-protected-resource/mcp"`,
    `scope="${supportedScopes.join(" ")}"`
  )
  return parts.join(", ")
}

export function isAllowedRedirect(value: string): boolean {
  let url: URL
  try {
    url = new URL(value)
  } catch {
    return false
  }
  if (url.username || url.password || url.hash) return false
  if (url.protocol === "https:") return url.hostname.length > 0
  if (url.protocol === "cursor:" || url.protocol === "grokbot:") return url.hostname.length > 0
  if (url.protocol !== "http:") return false
  const host = url.hostname.replace(/^\[|\]$/g, "")
  return host === "localhost" || host === "127.0.0.1" || host === "::1"
}

export function resourceMatches(origin: string, resource: string): boolean {
  if (!resource) return true
  let url: URL
  try {
    url = new URL(resource)
  } catch {
    return false
  }
  if (url.origin !== origin) return false
  const path = url.pathname.replace(/\/$/, "") || "/"
  return path === "/mcp" || path === "/"
}

export function protectedResource(origin: string): Record<string, unknown> {
  return {
    resource: `${origin}/mcp`,
    authorization_servers: [origin],
    scopes_supported: supportedScopes,
    bearer_methods_supported: ["header"],
  }
}

export async function register(request: Request, env: Env): Promise<Response> {
  let body: {
    client_name?: unknown
    redirect_uris?: unknown
    token_endpoint_auth_method?: unknown
  }
  try {
    body = (await request.json()) as typeof body
  } catch {
    return Response.json({ error: "invalid_client_metadata" }, { status: 400 })
  }
  if (String(body.token_endpoint_auth_method ?? "none") !== "none") {
    return Response.json(
      { error: "invalid_client_metadata", error_description: "Only public clients are supported." },
      { status: 400 }
    )
  }
  const redirects = Array.isArray(body.redirect_uris) ? body.redirect_uris.map((item) => String(item)) : []
  if (!redirects.length || redirects.length > 8 || redirects.some((uri) => !isAllowedRedirect(uri))) {
    return Response.json({ error: "invalid_redirect_uri" }, { status: 400 })
  }
  try {
    const created = await anonRpc<Record<string, unknown>>(env, "mcp_register_client", {
      p_client_name: String(body.client_name ?? "MCP client").slice(0, 120),
      p_redirect_uris: redirects,
    })
    return Response.json(created, { status: 201 })
  } catch (error) {
    return oauthError(error)
  }
}

export async function authorize(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url)
  if (request.method === "GET") {
    const resource = url.searchParams.get("resource") ?? ""
    if (!resourceMatches(url.origin, resource)) {
      return page("Connect Bills & Balance", "<p>This authorization request is for a different resource.</p>")
    }
    const clientId = url.searchParams.get("client_id") ?? ""
    const redirectUri = url.searchParams.get("redirect_uri") ?? ""
    if (!clientId || !isAllowedRedirect(redirectUri) || !url.searchParams.get("code_challenge")) {
      return page("Connect Bills & Balance", "<p>This authorization request is missing a client, redirect, or PKCE challenge.</p>")
    }
    const challenge = url.searchParams.get("code_challenge") ?? ""
    const state = url.searchParams.get("state") ?? ""
    const scope = url.searchParams.get("scope") ?? "ledger:read ledger:write"
    return page(
      "Connect Bills & Balance",
      `<h1>Connect Bills &amp; Balance</h1><p>Enter the pairing code from Manage Accounts → Connect Grok. Hyphens are optional.</p>
       <form method="post">
         <input type="hidden" name="client_id" value="${escapeHtml(clientId)}"/>
         <input type="hidden" name="redirect_uri" value="${escapeHtml(redirectUri)}"/>
         <input type="hidden" name="code_challenge" value="${escapeHtml(challenge)}"/>
         <input type="hidden" name="state" value="${escapeHtml(state)}"/>
         <input type="hidden" name="scope" value="${escapeHtml(scope)}"/>
         <input type="hidden" name="resource" value="${escapeHtml(resource)}"/>
         <label>Pairing code <input name="pair_code" required autocomplete="one-time-code"/></label>
         <button type="submit">Connect</button>
       </form>`
    )
  }

  const form = await request.formData()
  if (!resourceMatches(url.origin, String(form.get("resource") ?? ""))) {
    return page("Connect Bills & Balance", "<p>This authorization request is for a different resource.</p>")
  }
  const scopes = String(form.get("scope") ?? "")
    .split(/\s+/)
    .filter((scope) => scope === "ledger:read" || scope === "ledger:write")
  const code = await anonRpc<string>(env, "mcp_consume_pair_code", {
    p_code: normalizePairCode(String(form.get("pair_code") ?? "")),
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
  const origin = new URL(request.url).origin
  if (!resourceMatches(origin, String(form.get("resource") ?? ""))) {
    return Response.json({ error: "invalid_target" }, { status: 400 })
  }
  const grant = String(form.get("grant_type") ?? "")
  const clientId = String(form.get("client_id") ?? "")
  try {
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
  } catch (error) {
    return oauthError(error)
  }
}

function oauthError(error: unknown): Response {
  const message = error instanceof Error ? error.message : ""
  const match = message.match(/"(invalid_[a-z_]+)"/)
  const code = match?.[1] ?? "invalid_request"
  const grantErrors = new Set(["invalid_code", "invalid_code_verifier", "invalid_refresh", "invalid_pair_code"])
  return Response.json({ error: grantErrors.has(code) ? "invalid_grant" : code }, { status: 400 })
}

function escapeHtml(value: string): string {
  return value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;")
}
