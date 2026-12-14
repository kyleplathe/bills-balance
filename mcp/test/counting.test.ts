import { describe, expect, it } from "vitest"
import { cardNetLabel, normalizeTitle, spendingTotal } from "../src/counting"
import { salesTaxForWrite, tools, toolListPayload } from "../src/tools"

describe("spending rules", () => {
  it("counts a card purchase plus the checking payment once", () => {
    const total = spendingTotal([
      { kind: "spend", amount: 100 },
      { kind: "card_payment", amount: 100 },
      { kind: "card_payment", amount: 100 },
    ])
    expect(total).toBe(100)
  })

  it("shows the exact gap when the payment is less than spending", () => {
    expect(cardNetLabel(100, 40)).toBe("Spent $100.00 vs. Paid $40.00 → +$60.00 added")
    expect(cardNetLabel(40, 100)).toBe("Spent $40.00 vs. Paid $100.00 → -$60.00 paid down")
  })

  it("counts a transfer pair as zero", () => {
    expect(spendingTotal([
      { kind: "transfer", amount: 25 },
      { kind: "transfer", amount: 25 },
    ])).toBe(0)
  })

  it("nets refunds against spending", () => {
    expect(spendingTotal([
      { kind: "spend", amount: 100 },
      { kind: "refund", amount: 20 },
    ])).toBe(80)
  })

  it("normalizes titles the way statement import does", () => {
    expect(normalizeTitle("  STARBUCKS *123  ")).toBe("starbucks 123")
  })
})

describe("tool schemas", () => {
  it("marks reads read-only and writes as writes", () => {
    const listed = toolListPayload()
    const reads = listed.filter((tool) => tool.annotations.readOnlyHint)
    const writes = listed.filter((tool) => !tool.annotations.readOnlyHint)
    expect(reads.map((tool) => tool.name)).toEqual(tools.filter((tool) => tool.readOnly).map((tool) => tool.name))
    expect(writes.length).toBeGreaterThan(0)
    expect(reads.some((tool) => tool.name === "spending_summary")).toBe(true)
    expect(writes.some((tool) => tool.name === "record_card_payment")).toBe(true)
    expect(writes.every((tool) => tool.annotations.readOnlyHint === false)).toBe(true)
  })

  it("accepts sales tax on ledger writes and keeps null distinct from zero", () => {
    const add = tools.find((tool) => tool.name === "add_ledger_entry")
    const batch = tools.find((tool) => tool.name === "batch_upsert_ledger_entries")
    const properties = add?.inputSchema.properties as Record<string, unknown>
    expect(properties.sales_tax_amount).toBeTruthy()
    expect(batch?.description).toContain("sales_tax_amount")
    expect(salesTaxForWrite(undefined)).toBeNull()
    expect(salesTaxForWrite(null)).toBeNull()
    expect(salesTaxForWrite("")).toBeNull()
    expect(salesTaxForWrite(0)).toBe(0)
    expect(salesTaxForWrite("0")).toBe(0)
    expect(salesTaxForWrite("1.25")).toBe(1.25)
    expect(salesTaxForWrite(1.25)).toBe(1.25)
  })

  it("exposes whoami and sync_status", () => {
    expect(tools.some((tool) => tool.name === "whoami")).toBe(true)
    expect(tools.some((tool) => tool.name === "sync_status")).toBe(true)
  })
})
