import { afterEach, describe, expect, it } from "vitest"
import { callTool, tools } from "../src/tools"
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
  scopes: ["ledger:read", "ledger:write"],
}

const billId = "00000000-0000-4000-8000-000000000010"
const seriesId = "00000000-0000-4000-8000-000000000020"
const legacyId = "00000000-0000-4000-8000-000000000030"
const version = "2026-12-27T12:00:00.123456+00:00"
const originalFetch = globalThis.fetch

afterEach(() => {
  globalThis.fetch = originalFetch
})

interface Call {
  path: string
  method: string
  body: Record<string, unknown> | null
}

function mock(options: {
  bill?: Record<string, unknown> | null
  markers?: Array<Record<string, unknown>>
  deleted?: boolean
  writeError?: { code: string; message: string; details?: string }
} = {}) {
  const calls: Call[] = []
  const bill = options.bill === undefined ? {
    id: billId, series_id: seriesId, due_day: "2027-01-16",
    recurrence_type: "monthly", is_paid: false, updated_at: version,
  } : options.bill

  globalThis.fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input))
    const path = url.pathname.replace("/rest/v1/", "") + url.search
    const method = init?.method ?? "GET"
    const body = init?.body ? JSON.parse(String(init.body)) as Record<string, unknown> : null
    calls.push({ path, method, body })
    const json = (value: unknown, status = 200) => new Response(JSON.stringify(value), { status })

    if (method === "GET") {
      if (path.startsWith("bills?")) return json(bill ? [bill] : [])
      if (path.startsWith("bill_series_deletions?")) return json(options.markers ?? [])
      if (path.startsWith("deletions?")) return json(options.deleted ? [{ id: billId }] : [])
    } else {
      if (options.writeError) return json(options.writeError, 400)
      if (path.startsWith("rpc/")) return json({ ok: true })
      return json([body])
    }
    return json({ message: "unexpected request" }, 500)
  }
  return calls
}

const writes = (calls: Call[]) => calls.filter((call) => call.method !== "GET")
const ended = {
  series_id: seriesId, bill_id: legacyId, due_day: "2027-01-16", deletion_type: "end_series",
}
const skipped = {
  series_id: seriesId, bill_id: legacyId, due_day: "2027-01-16", deletion_type: "skip_occurrence",
}

describe("creating and updating bills", () => {
  it("starts a genuinely new series even when name and amount match an ended series", async () => {
    const calls = mock({ markers: [ended] })
    await callTool(env, session, "create_bill", {
      name: "Affirm.com", amount: "31.14", due_day: "2027-02-16",
      recurrence_type: "monthly", recurrence_interval: 1,
    })
    const body = writes(calls)[0].body!
    expect(body.id).toMatch(/^[0-9a-f-]{36}$/)
    expect(body.series_id).toMatch(/^[0-9a-f-]{36}$/)
    expect(body.series_id).not.toBe(seriesId)
  })

  it.each([
    [ended, /series has ended/],
    [skipped, /occurrence was skipped/],
  ])("rejects creating a blocked occurrence", async (marker, message) => {
    const calls = mock({ markers: [marker] })
    await expect(callTool(env, session, "create_bill", {
      name: "Bill", amount: "10", due_day: "2027-01-16",
      recurrence_type: "monthly", recurrence_interval: 1, series_id: seriesId,
    })).rejects.toThrow(message)
    expect(writes(calls)).toHaveLength(0)
  })

  it("rejects a series identified by a legacy bill alias", async () => {
    mock({ markers: [ended] })
    await expect(callTool(env, session, "create_bill", {
      name: "Bill", amount: "10", due_day: "2027-03-16",
      recurrence_type: "monthly", series_id: legacyId,
    })).rejects.toThrow(/series has ended/)
  })

  it("allows another occurrence after a skipped one", async () => {
    const calls = mock({ markers: [skipped] })
    await callTool(env, session, "create_bill", {
      name: "Bill", amount: "10", due_day: "2027-02-16",
      recurrence_type: "monthly", recurrence_interval: 1, series_id: seriesId,
    })
    expect(writes(calls)[0].body?.series_id).toBe(seriesId)
  })

  it.each([
    [ended, { recurrence_type: "monthly" }, /series has ended/],
    [skipped, { due_day: "2027-01-16" }, /occurrence was skipped/],
  ])("rejects updates that recreate blocked bills", async (marker, patch, message) => {
    const calls = mock({
      bill: {
        id: billId, series_id: seriesId,
        due_day: marker.deletion_type === "end_series" ? "2026-12-16" : "2026-12-16",
        recurrence_type: "none", is_paid: false, updated_at: version,
      },
      markers: [marker],
    })
    await expect(callTool(env, session, "update_bill", { id: billId, ...patch })).rejects.toThrow(message)
    expect(writes(calls)).toHaveLength(0)
  })

  it("reports an update to a permanently deleted bill", async () => {
    mock({ bill: null, deleted: true })
    await expect(callTool(env, session, "update_bill", { id: billId, notes: "x" }))
      .rejects.toThrow(/permanently deleted/)
  })

  it.each([
    ["BD001", "bill_deleted", /permanently deleted/],
    ["BD002", "bill_occurrence_skipped", /occurrence was skipped/],
    ["BD003", "bill_series_ended", /series has ended/],
  ])("translates concurrent database rejection %s", async (code, message, expected) => {
    mock({ writeError: { code, message, details: billId } })
    await expect(callTool(env, session, "create_bill", {
      name: "Bill", amount: "10", due_day: "2027-01-16",
      recurrence_type: "monthly", recurrence_interval: 1, series_id: seriesId,
    })).rejects.toThrow(expected)
    await expect(callTool(env, session, "update_bill", { id: billId, notes: "changed" }))
      .rejects.toThrow(expected)
  })

  it("preserves unrelated database errors", async () => {
    mock({ writeError: { code: "P0001", message: "duplicate_bill" } })
    await expect(callTool(env, session, "update_bill", { id: billId, notes: "changed" }))
      .rejects.toThrow(/duplicate_bill/)
  })
})

describe("deleting bills", () => {
  it("requires an explicit choice for recurring bills", async () => {
    const calls = mock()
    await expect(callTool(env, session, "delete_bill", { id: billId }))
      .rejects.toThrow(/skip_occurrence.*end_series/)
    expect(writes(calls)).toHaveLength(0)
  })

  it.each([
    ["skip_occurrence", "skip_bill_occurrence"],
    ["end_series", "end_bill_series"],
  ])("uses the atomic RPC for %s", async (choice, rpc) => {
    const calls = mock()
    await callTool(env, session, "delete_bill", { id: billId, deletion_type: choice })
    expect(writes(calls)).toEqual([{
      path: `rpc/${rpc}`, method: "POST",
      body: { p_bill_id: billId, p_expected_updated_at: version },
    }])
  })

  it("deletes a one-time bill through the skip RPC", async () => {
    const calls = mock({
      bill: {
        id: billId, series_id: null, due_day: "2027-01-16",
        recurrence_type: "none", is_paid: false, updated_at: version,
      },
    })
    await callTool(env, session, "delete_bill", { id: billId })
    expect(writes(calls)[0].path).toBe("rpc/skip_bill_occurrence")
  })

  it("requires a choice for legacy recurring bills", async () => {
    const calls = mock({
      bill: {
        id: billId, series_id: null, due_day: "2027-01-16",
        recurrence_type: "monthly", is_paid: false, updated_at: version,
      },
    })
    await expect(callTool(env, session, "delete_bill", { id: billId }))
      .rejects.toThrow(/Choose how to delete/)
    expect(writes(calls)).toHaveLength(0)
  })

  it("requires ending the series when a loan is paid off", async () => {
    const calls = mock()
    await expect(callTool(env, session, "delete_bill", {
      id: billId, deletion_type: "skip_occurrence", loan_paid_off: true,
    })).rejects.toThrow(/paid-off loan requires/)
    expect(writes(calls)).toHaveLength(0)
    await callTool(env, session, "delete_bill", {
      id: billId, deletion_type: "end_series", loan_paid_off: true,
    })
    expect(writes(calls)[0].path).toBe("rpc/end_bill_series")
  })

  it("preserves paid bills when skipping and allows ending their series", async () => {
    const calls = mock({
      bill: {
        id: billId, series_id: seriesId, due_day: "2027-01-16",
        recurrence_type: "monthly", is_paid: true, updated_at: version,
      },
    })
    await expect(callTool(env, session, "delete_bill", {
      id: billId, deletion_type: "skip_occurrence",
    })).rejects.toThrow(/payment history is preserved/)
    expect(writes(calls)).toHaveLength(0)
    await callTool(env, session, "delete_bill", { id: billId, deletion_type: "end_series" })
    expect(writes(calls)[0].path).toBe("rpc/end_bill_series")
  })

  it("passes through the caller's expected version and reports conflicts", async () => {
    const calls = mock({ writeError: { code: "P0001", message: "stale_write" } })
    await expect(callTool(env, session, "delete_bill", {
      id: billId, deletion_type: "end_series", expected_updated_at: "2026-12-01T00:00:00Z",
    })).rejects.toThrow(/changed since it was read/)
    expect(writes(calls)[0].body?.p_expected_updated_at).toBe("2026-12-01T00:00:00Z")
  })

  it("rejects invalid choices and missing bills", async () => {
    const calls = mock({ bill: null })
    await expect(callTool(env, session, "delete_bill", { id: billId, deletion_type: "all" }))
      .rejects.toThrow(/deletion_type must be/)
    await expect(callTool(env, session, "delete_bill", { id: billId }))
      .rejects.toThrow(/Bill not found/)
    expect(writes(calls)).toHaveLength(0)
  })

  it("documents the deletion choices in the tool schema", () => {
    const schema = tools.find((item) => item.name === "delete_bill")!.inputSchema as {
      properties: Record<string, { enum?: string[] }>
    }
    expect(schema.properties.deletion_type.enum).toEqual(["skip_occurrence", "end_series"])
  })
})
