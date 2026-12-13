import type { Env } from "./env"
import { signUserJwt } from "./jwt"

export interface Session {
  userId: string
  clientId: string
  scopes: string[]
}

function restUrl(env: Env, path: string): string {
  return `${env.SUPABASE_URL.replace(/\/$/, "")}/rest/v1/${path}`
}

async function readError(response: Response): Promise<string> {
  const text = await response.text()
  return text.slice(0, 500) || response.statusText
}

export async function anonRpc<T>(env: Env, fn: string, args: Record<string, unknown>): Promise<T> {
  const response = await fetch(restUrl(env, `rpc/${fn}`), {
    method: "POST",
    headers: {
      apikey: env.SUPABASE_ANON_KEY,
      Authorization: `Bearer ${env.SUPABASE_ANON_KEY}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(args),
  })
  if (!response.ok) throw new Error(await readError(response))
  return (await response.json()) as T
}

export async function resolveSession(env: Env, token: string): Promise<Session | null> {
  const row = await anonRpc<{ user_id: string; client_id: string; scopes: string[] } | null>(
    env,
    "mcp_resolve_token",
    { p_token: token }
  )
  if (!row?.user_id) return null
  return { userId: row.user_id, clientId: row.client_id, scopes: row.scopes ?? [] }
}

async function userHeaders(env: Env, userId: string): Promise<Headers> {
  const issuer = `${env.SUPABASE_URL.replace(/\/$/, "")}/auth/v1`
  const jwt = await signUserJwt(env.SUPABASE_JWT_SECRET, userId, issuer)
  return new Headers({
    apikey: env.SUPABASE_ANON_KEY,
    Authorization: `Bearer ${jwt}`,
    "Content-Type": "application/json",
  })
}

export async function userRpc<T>(
  env: Env,
  userId: string,
  fn: string,
  args: Record<string, unknown>
): Promise<T> {
  const headers = await userHeaders(env, userId)
  const response = await fetch(restUrl(env, `rpc/${fn}`), {
    method: "POST",
    headers,
    body: JSON.stringify(args),
  })
  if (!response.ok) throw new Error(await readError(response))
  if (response.status === 204) return undefined as T
  const text = await response.text()
  return text ? (JSON.parse(text) as T) : (undefined as T)
}

export async function userRest<T>(
  env: Env,
  userId: string,
  path: string,
  init: RequestInit = {}
): Promise<T> {
  const headers = await userHeaders(env, userId)
  const extra = new Headers(init.headers)
  extra.forEach((value, key) => headers.set(key, value))
  if (!headers.has("Prefer")) headers.set("Prefer", "return=representation")
  const response = await fetch(restUrl(env, path), { ...init, headers })
  if (!response.ok) throw new Error(await readError(response))
  if (response.status === 204) return undefined as T
  const text = await response.text()
  return text ? (JSON.parse(text) as T) : (undefined as T)
}

export function allows(scopes: string[], write: boolean): boolean {
  if (write) return scopes.includes("ledger:write")
  return scopes.includes("ledger:read") || scopes.includes("ledger:write")
}
