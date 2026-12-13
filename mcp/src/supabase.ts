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

async function userFetch(env: Env, userId: string, path: string, init: RequestInit = {}): Promise<Response> {
  const headers = await userHeaders(env, userId)
  const extra = new Headers(init.headers)
  extra.forEach((value, key) => headers.set(key, value))
  if (!headers.has("Prefer")) headers.set("Prefer", "return=representation")
  return fetch(restUrl(env, path), { ...init, headers })
}

export async function userRest<T>(
  env: Env,
  userId: string,
  path: string,
  init: RequestInit = {}
): Promise<T> {
  const response = await userFetch(env, userId, path, init)
  if (!response.ok) throw new Error(await readError(response))
  if (response.status === 204) return undefined as T
  const text = await response.text()
  return text ? (JSON.parse(text) as T) : (undefined as T)
}

/** PostgREST `db-max-rows` (Supabase default 1,000) is a hard cap on each response. */
export const restPageSize = 1000

export function contentRangeStart(header: string | null): number | null {
  if (!header) return null
  const match = /^(\d+)-/.exec(header.trim())
  if (!match) return null
  const start = Number(match[1])
  return Number.isFinite(start) ? start : null
}

/**
 * Follow Range pages until a short page. `rangeStart` is the Content-Range start, when the server sends one.
 * A repeated page means Range was ignored and the first 1,000 rows would be summed forever.
 */
export async function collectPages<T>(
  fetchPage: (offset: number, limit: number) => Promise<{ rows: T[]; rangeStart: number | null }>
): Promise<T[]> {
  const rows: T[] = []
  let offset = 0
  let previousFirst: string | null = null
  for (let page = 0; page < 10_000; page += 1) {
    const result = await fetchPage(offset, restPageSize)
    if (result.rangeStart !== null && result.rangeStart !== offset) {
      throw new Error(`PostgREST ignored Range (asked for ${offset}, got ${result.rangeStart}).`)
    }
    if (result.rows.length === 0) return rows
    const first = JSON.stringify(result.rows[0])
    if (previousFirst !== null && first === previousFirst) {
      throw new Error("PostgREST repeated a page, so Range was ignored.")
    }
    previousFirst = first
    rows.push(...result.rows)
    if (result.rows.length < restPageSize) return rows
    offset += result.rows.length
  }
  throw new Error("Stopped after 10000 pages.")
}

/** Every row of a growing table. Callers must include a unique `order=` so pages do not skip. */
export async function userRestAll<T>(env: Env, userId: string, path: string): Promise<T[]> {
  return collectPages(async (offset, limit) => {
    const response = await userFetch(env, userId, path, {
      headers: {
        Range: `${offset}-${offset + limit - 1}`,
        "Range-Unit": "items",
      },
    })
    if (response.status === 416) return { rows: [], rangeStart: null }
    if (!response.ok) throw new Error(await readError(response))
    const text = await response.text()
    const parsed: unknown = text ? JSON.parse(text) : []
    if (!Array.isArray(parsed)) throw new Error("Expected a JSON array from PostgREST.")
    return {
      rows: parsed as T[],
      rangeStart: contentRangeStart(response.headers.get("Content-Range")),
    }
  })
}

export function allows(scopes: string[], write: boolean): boolean {
  if (write) return scopes.includes("ledger:write")
  return scopes.includes("ledger:read") || scopes.includes("ledger:write")
}
