import type { Env } from "./env"
import { authorize, metadata, token } from "./oauth"
import { resolveSession } from "./supabase"
import { callTool, toolListPayload } from "./tools"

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
      if (url.pathname === "/.well-known/oauth-authorization-server" || url.pathname === "/.well-known/oauth-protected-resource") {
        return Response.json(metadata(url.origin))
      }
      if (url.pathname === "/authorize") return await authorize(request, env)
      if (url.pathname === "/token" && request.method === "POST") return await token(request, env)
      if (url.pathname === "/mcp" || url.pathname === "/") return await mcp(request, env)
      return new Response("Not found", { status: 404 })
    } catch (error) {
      const message = error instanceof Error ? error.message : "Request failed"
      console.log(JSON.stringify({ level: "error", path: url.pathname, message }))
      if (url.pathname === "/mcp" || url.pathname === "/") {
        return rpc({ jsonrpc: "2.0", id: null }, { code: -32000, message })
      }
      return Response.json({ error: message }, { status: 400 })
    }
  },
}

async function mcp(request: Request, env: Env): Promise<Response> {
  if (request.method !== "POST") return new Response("Method not allowed", { status: 405 })
  const body = (await request.json()) as RpcRequest
  const header = request.headers.get("authorization") ?? ""
  const bearer = header.toLowerCase().startsWith("bearer ") ? header.slice(7).trim() : ""

  if (body.method === "initialize") {
    return rpc(body, null, {
      protocolVersion: "2025-03-26",
      capabilities: { tools: { listChanged: false } },
      serverInfo: { name: "bills-balance", version: "2.0.0" },
    })
  }
  if (body.method === "notifications/initialized" || body.method === "ping") {
    return rpc(body, null, {})
  }

  const session = bearer ? await resolveSession(env, bearer) : null
  if (!session) return rpc(body, { code: -32001, message: "Unauthorized" })

  if (body.method === "tools/list") return rpc(body, null, { tools: toolListPayload() })
  if (body.method === "tools/call") {
    const name = body.params?.name ?? ""
    const args = body.params?.arguments ?? {}
    const result = await callTool(env, session, name, args)
    return rpc(body, null, { content: [{ type: "text", text: JSON.stringify(result) }] })
  }
  return rpc(body, { code: -32601, message: `Unknown method ${body.method ?? ""}` })
}

function rpc(request: RpcRequest, error: { code: number; message: string } | null, result?: unknown): Response {
  const payload = error
    ? { jsonrpc: "2.0", id: request.id ?? null, error }
    : { jsonrpc: "2.0", id: request.id ?? null, result }
  return Response.json(payload)
}
