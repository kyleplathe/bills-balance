import { describe, expect, it, afterEach } from "vitest"
import { collectPages, contentRangeStart, restPageSize } from "../src/supabase"
import { callTool } from "../src/tools"
import type { Env } from "../src/env"
import type { Session } from "../src/supabase"

const env: Env = {
  SUPABASE_URL: "https://example.supabase.co",
  SUPABASE_ANON_KEY: "anon",
  SUPABASE_JWT_SECRET: "test-secret-test-secret-test-secret",
}

const session: Session = {
  userId: "00000000-0000-4000-8000-000000000001",
  clientId: "client",
  scopes: ["ledger:read"],
}

const originalFetch = globalThis.fetch

afterEach(() => {
  globalThis.fetch = originalFetch
})

describe("pages past the 1000-row cap", () => {
  it("reads the start of a Content-Range", () => {
    expect(contentRangeStart("1000-1306/1307")).toBe(1000)
    expect(contentRangeStart("0-999/*")).toBe(0)
    expect(contentRangeStart("*/0")).toBeNull()
    expect(contentRangeStart(null)).toBeNull()
  })

  it("keeps summing after the first page", async () => {
    const all = Array.from({ length: 1307 }, (_, index) => ({ amount: index === 1000 ? 28251 : 1 }))
    const rows = await collectPages<typeof all[number]>((offset, limit) => {
      expect(limit).toBe(restPageSize)
      return Promise.resolve({ rows: all.slice(offset, offset + limit), rangeStart: offset })
    })
    const sum = (items: Array<{ amount: number }>) => items.reduce((total, row) => total + row.amount, 0)
    expect(rows).toHaveLength(1307)
    expect(sum(rows)).toBe(sum(all))
    expect(sum(all.slice(0, 1000))).toBe(1000)
    expect(sum(rows)).not.toBe(1000)
  })

  it("stops when the next page is empty", async () => {
    const calls: number[] = []
    const rows = await collectPages<number>((offset) => {
      calls.push(offset)
      if (offset === 0) return Promise.resolve({ rows: Array.from({ length: 1000 }, (_, index) => index), rangeStart: 0 })
      return Promise.resolve({ rows: [], rangeStart: null })
    })
    expect(rows).toHaveLength(1000)
    expect(calls).toEqual([0, 1000])
  })

  it("refuses a server that repeats the first page", async () => {
    const page = Array.from({ length: 1000 }, (_, index) => index)
    await expect(collectPages(() => Promise.resolve({ rows: page, rangeStart: null }))).rejects.toThrow(/repeated a page/)
  })

  it("refuses a Content-Range that does not match the request", async () => {
    await expect(collectPages(() => Promise.resolve({ rows: [{ id: 1 }], rangeStart: 5 }))).rejects.toThrow(/ignored Range/)
  })
})

describe("list_accounts", () => {
  it("asks SQL for balances and does not select ledger_entries", async () => {
    const urls: string[] = []
    globalThis.fetch = async (input: RequestInfo | URL) => {
      const url = String(input)
      urls.push(url)
      if (url.endsWith("/rest/v1/rpc/list_accounts")) {
        return new Response(JSON.stringify([
          { id: "blaze", cleared_balance: 315.61, current_balance: 315.61, available_balance: 315.61 },
          { id: "instakyle", cleared_balance: 517.07, current_balance: 423.98, available_balance: 423.98 },
        ]), { status: 200 })
      }
      return new Response("unexpected", { status: 500 })
    }

    const result = await callTool(env, session, "list_accounts", { time_zone: "America/Chicago" })
    expect(urls).toEqual(["https://example.supabase.co/rest/v1/rpc/list_accounts"])
    expect(JSON.stringify(urls)).not.toContain("ledger_entries")
    expect(result).toEqual([
      { id: "blaze", cleared_balance: 315.61, current_balance: 315.61, available_balance: 315.61 },
      { id: "instakyle", cleared_balance: 517.07, current_balance: 423.98, available_balance: 423.98 },
    ])
  })
})

describe("list reads", () => {
  it("pages bills and income past 1000 rows", async () => {
    const bills = Array.from({ length: 1001 }, (_, index) => ({ id: `bill-${index}` }))
    const income = Array.from({ length: 1001 }, (_, index) => ({ id: `pay-${index}` }))
    const ranges: string[] = []

    globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const range = new Headers(init?.headers).get("Range")
      ranges.push(`${url.includes("paychecks") ? "paychecks" : "bills"} ${range}`)
      const [start, end] = (range ?? "0-0").split("-").map(Number)
      const source = url.includes("paychecks") ? income : bills
      const slice = source.slice(start, end + 1)
      const last = start + slice.length - 1
      return new Response(JSON.stringify(slice), {
        status: 200,
        headers: slice.length ? { "Content-Range": `${start}-${last}/${source.length}` } : { "Content-Range": `*/${source.length}` },
      })
    }

    const listedBills = await callTool(env, session, "list_bills", {})
    const listedIncome = await callTool(env, session, "list_income", {})
    expect(listedBills).toHaveLength(1001)
    expect(listedIncome).toHaveLength(1001)
    expect(ranges).toEqual([
      "bills 0-999",
      "bills 1000-1999",
      "paychecks 0-999",
      "paychecks 1000-1999",
    ])
  })
})
