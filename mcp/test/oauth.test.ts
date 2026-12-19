import { describe, expect, it } from "vitest"
import { challengeHeader, isAllowedRedirect, metadata, normalizePairCode, protectedResource, resourceMatches } from "../src/oauth"

const origin = "https://bills-balance-mcp.example.workers.dev"

describe("oauth discovery", () => {
  it("advertises registration and the protected resource", () => {
    expect(metadata(origin)).toMatchObject({
      issuer: origin,
      authorization_endpoint: `${origin}/authorize`,
      token_endpoint: `${origin}/token`,
      registration_endpoint: `${origin}/register`,
      code_challenge_methods_supported: ["S256"],
      token_endpoint_auth_methods_supported: ["none"],
    })
    expect(protectedResource(origin)).toMatchObject({
      resource: `${origin}/mcp`,
      authorization_servers: [origin],
      bearer_methods_supported: ["header"],
    })
  })

  it("challenges with the path-specific metadata URL and scopes", () => {
    const header = challengeHeader(origin, false)
    expect(header).toContain(`resource_metadata="${origin}/.well-known/oauth-protected-resource/mcp"`)
    expect(header).toContain('scope="ledger:read ledger:write"')
    expect(header).not.toContain("error=")
    expect(challengeHeader(origin, true)).toContain('error="invalid_token"')
  })

  it("accepts desktop and loopback redirects and rejects other schemes", () => {
    expect(isAllowedRedirect("cursor://anysphere.cursor-mcp/oauth/callback")).toBe(true)
    expect(isAllowedRedirect("grokbot://oauth/callback")).toBe(true)
    expect(isAllowedRedirect("https://www.cursor.com/agents/mcp/oauth/callback")).toBe(true)
    expect(isAllowedRedirect("http://127.0.0.1:33418/callback")).toBe(true)
    expect(isAllowedRedirect("http://localhost/callback")).toBe(true)
    expect(isAllowedRedirect("javascript:alert(1)")).toBe(false)
    expect(isAllowedRedirect("http://evil.example/callback")).toBe(false)
    expect(isAllowedRedirect("data:text/html,hi")).toBe(false)
  })

  it("treats the MCP path as the resource, ignoring a cache-busting query", () => {
    expect(resourceMatches(origin, `${origin}/mcp`)).toBe(true)
    expect(resourceMatches(origin, `${origin}/mcp?v=2`)).toBe(true)
    expect(resourceMatches(origin, "")).toBe(true)
    expect(resourceMatches(origin, "https://other.example/mcp")).toBe(false)
  })

  it("accepts a pairing code typed with a hyphen or spaces", () => {
    expect(normalizePairCode("ab23-cd45")).toBe("AB23CD45")
    expect(normalizePairCode(" ab23 cd45 ")).toBe("AB23CD45")
  })
})
