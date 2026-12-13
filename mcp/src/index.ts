import type { Env } from "./env"
import { authorize, challengeHeader, metadata, protectedResource, register, token } from "./oauth"
import { resolveSession, type Session } from "./supabase"
import { callTool, toolListPayload } from "./tools"

const protocolVersion = "2025-03-26"

interface RpcRequest {
  jsonrpc?: string
  id?: string | number | null
  method?: string
  params?: { name?: string; arguments?: Record<string, unknown> }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url)
    try {
      if (request.method === "OPTIONS") return cors(new Response(null, { status: 204 }))
      if (url.pathname === "/.well-known/oauth-authorization-server" || url.pathname === "/.well-known/openid-configuration") {
        return cors(Response.json(metadata(url.origin), { headers: { "Cache-Control": "no-store" } }))
      }
      if (url.pathname === "/.well-known/oauth-protected-resource" || url.pathname === "/.well-known/oauth-protected-resource/mcp") {
        return cors(Response.json(protectedResource(url.origin), { headers: { "Cache-Control": "no-store" } }))
      }
      if (url.pathname === "/register" && request.method === "POST") return cors(await register(request, env))
      if (url.pathname === "/authorize") return cors(await authorize(request, env))
      if (url.pathname === "/token" && request.method === "POST") return cors(await token(request, env))
      if (url.pathname === "/mcp" || url.pathname === "/") return cors(await mcp(request, env))
      return new Response("Not found", { status: 404 })
    } catch (error) {
      const message = error instanceof Error ? error.message : "Request failed"
      console.log(JSON.stringify({ level: "error", path: url.pathname, message }))
      if (url.pathname === "/mcp" || url.pathname === "/") {
        return cors(rpc(request, { jsonrpc: "2.0", id: null }, { code: -32000, message }))
      }
      return cors(Response.json({ error: "invalid_request" }, { status: 400 }))
    }
  },
}

async function mcp(request: Request, env: Env): Promise<Response> {
  if (request.method === "GET") {
    const auth = await authenticate(request, env)
    if (!auth.ok) return unauthorized(request, null, auth.invalid)
    return new Response("Method not allowed", { status: 405, headers: { "MCP-Protocol-Version": protocolVersion } })
  }
  if (request.method !== "POST") return new Response("Method not allowed", { status: 405 })
  const body = (await request.json()) as RpcRequest
  const auth = await authenticate(request, env)
  if (!auth.ok) return unauthorized(request, body, auth.invalid)

  if (body.method === "initialize") {
    return rpc(request, body, null, {
      protocolVersion,
      capabilities: { tools: { listChanged: false } },
      serverInfo: { name: "bills-balance", version: "2.2.0" },
    })
  }
  if (body.method === "notifications/initialized") {
    return new Response(null, { status: 202, headers: { "MCP-Protocol-Version": protocolVersion } })
  }
  if (body.method === "ping") return rpc(request, body, null, {})
  if (body.method === "tools/list") return rpc(request, body, null, { tools: toolListPayload() })
  if (body.method === "tools/call") {
    const name = body.params?.name ?? ""
    const args = body.params?.arguments ?? {}
    const result = await callTool(env, auth.session, name, args)
    return rpc(request, body, null, { content: [{ type: "text", text: JSON.stringify(result) }] })
  }
  return rpc(request, body, { code: -32601, message: `Unknown method ${body.method ?? ""}` })
}

async function authenticate(request: Request, env: Env): Promise<{ ok: true; session: Session } | { ok: false; invalid: boolean }> {
  const header = request.headers.get("authorization") ?? ""
  const bearer = header.toLowerCase().startsWith("bearer ") ? header.slice(7).trim() : ""
  if (!bearer) return { ok: false, invalid: false }
  const session = await resolveSession(env, bearer)
  if (!session) return { ok: false, invalid: true }
  return { ok: true, session }
}

function unauthorized(request: Request, body: RpcRequest | null, invalidToken: boolean): Response {
  const origin = new URL(request.url).origin
  return Response.json(
    { jsonrpc: "2.0", id: body?.id ?? null, error: { code: -32001, message: "Unauthorized" } },
    {
      status: 401,
      headers: {
        "MCP-Protocol-Version": protocolVersion,
        "WWW-Authenticate": challengeHeader(origin, invalidToken),
        "Cache-Control": "no-store",
      },
    }
  )
}

function cors(response: Response): Response {
  const headers = new Headers(response.headers)
  headers.set("Access-Control-Allow-Origin", "*")
  headers.set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
  headers.set("Access-Control-Allow-Headers", "Authorization, Content-Type, Accept, MCP-Protocol-Version, Last-Event-ID")
  headers.set("Access-Control-Expose-Headers", "WWW-Authenticate, MCP-Protocol-Version")
  headers.set("Access-Control-Max-Age", "600")
  return new Response(response.body, { status: response.status, statusText: response.statusText, headers })
}

function rpc(request: Request, body: RpcRequest, error: { code: number; message: string } | null, result?: unknown): Response {
  const payload = error
    ? { jsonrpc: "2.0", id: body.id ?? null, error }
    : { jsonrpc: "2.0", id: body.id ?? null, result }
  const headers = { "MCP-Protocol-Version": protocolVersion }
  if ((request.headers.get("accept") || "").includes("text/event-stream")) {
    return new Response(`event: message\ndata: ${JSON.stringify(payload)}\n\n`, {
      headers: { ...headers, "Content-Type": "text/event-stream", "Cache-Control": "no-cache" },
    })
  }
  return Response.json(payload, { headers })
}
