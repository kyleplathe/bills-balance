import type { Env } from "./env"
import { allows, userRest, userRestAll, userRpc, type Session } from "./supabase"

export interface ToolDef {
  name: string
  description: string
  inputSchema: Record<string, unknown>
  readOnly: boolean
}

const day = { type: "string", description: "Calendar day YYYY-MM-DD." }
const uuid = { type: "string", description: "UUID." }
const money = { type: "string", description: "Decimal amount as a string, such as 12.34." }

const ledgerFields = {
  merchant_name: { type: "string" },
  kind: {
    type: "string",
    enum: ["spend", "income", "transfer", "card_payment", "fee", "refund", "adjustment"],
  },
  external_id: { type: "string" },
  source: { type: "string", enum: ["manual", "plaid", "csv", "strike", "mcp"] },
  transfer_group_id: uuid,
  is_business_expense: { type: "boolean" },
  tax_category: { type: "string" },
  receipt_note: { type: "string" },
  sales_tax_amount: {
    type: "string",
    description: "USD sales tax included in amount. 0 means exempt. Omit or null when unknown.",
  },
  btc_amount: money,
  usd_amount: money,
  btc_price_at_transaction: money,
  pending: { type: "boolean" },
  import_batch_id: uuid,
}

function tool(name: string, description: string, properties: Record<string, unknown>, required: string[], readOnly: boolean): ToolDef {
  return {
    name,
    description,
    readOnly,
    inputSchema: { type: "object", properties, required, additionalProperties: false },
  }
}

export const tools: ToolDef[] = [
  tool("whoami", "Who the token belongs to, row counts, last write per table, and scopes. Same payload as sync_status. When the ledger is empty, message explains that data is still only on the device.", {}, [], true),
  tool("sync_status", "Row counts and last write time per table for the signed-in user, plus token scopes. When the ledger is empty, message explains that data is still only on the device.", {}, [], true),
  tool("list_accounts", "List accounts with cleared and current balances. Cleared is the starting balance plus reconciled entries. Available is the current balance minus unpaid bills due inside the profile projection window.", { time_zone: { type: "string" } }, [], true),
  tool("list_upcoming_bills", "List unpaid bills due on or after today.", { time_zone: { type: "string" } }, [], true),
  tool("list_bills", "List bills. Filter by paid state, date range, and account.", { is_paid: { type: "boolean" }, start_day: day, end_day: day, account_id: uuid }, [], true),
  tool("get_bill", "Fetch one bill by id.", { id: uuid }, ["id"], true),
  tool("list_income", "List income schedules (paychecks).", { account_id: uuid }, [], true),
  tool("list_transactions", "List ledger entries across accounts. Optional filters and a cursor from the previous page.", {
    account_id: uuid, scope: { type: "string", enum: ["all", "personal", "business"] }, kind: { type: "string" },
    category: { type: "string" }, merchant: { type: "string" }, is_business_expense: { type: "boolean" },
    tax_category: { type: "string" }, min_amount: money, max_amount: money, is_reconciled: { type: "boolean" },
    search: { type: "string" }, start_day: day, end_day: { type: "string", description: "Exclusive end day YYYY-MM-DD." },
    cursor: { type: "string" }, limit: { type: "integer" },
  }, [], true),
  tool("spending_summary", "Spending for a week, month, or year. Week starts Sunday. Purchases count, including purchases on credit accounts. Transfers and card payments never count and are returned in excluded. Refunds net against spending.", {
    period: { type: "string", enum: ["week", "month", "year"] }, day, time_zone: { type: "string" },
    scope: { type: "string", enum: ["all", "personal", "business"] },
    account_ids: { type: "array", items: uuid },
    group_by: { type: "string", enum: ["category", "merchant", "account", "day", "month"] },
    include_transactions: { type: "boolean" }, compare_to_previous: { type: "boolean" },
  }, ["period"], true),
  tool("credit_card_report", "For each credit card in the month: card spending grouped by category and by merchant, checking-side payments matched to that card, and the net gap (Spent $X vs. Paid $Y).", {
    month: day, scope: { type: "string", enum: ["all", "personal", "business"] },
  }, ["month"], true),
  tool("tax_expense_report", "Schedule C totals for business expenses, untagged business-account expenses, and personal-account rows marked as business (owner-paid). Meals (50%) report a deductible half.", {
    year: { type: "integer" }, include_untagged: { type: "boolean" },
  }, ["year"], true),
  tool("reconciliation_summary", "Compare a statement ending balance to the cleared ledger balance through statement_end_day.", {
    account_id: uuid, statement_end_day: day, statement_ending_balance: { type: "number" },
  }, ["account_id", "statement_end_day", "statement_ending_balance"], true),
  tool("create_account", "Create an account. scope is personal or business.", {
    name: { type: "string" }, type: { type: "string" }, scope: { type: "string", enum: ["personal", "business"] },
    starting_balance: money, currency: { type: "string" }, institution: { type: "string" }, last4: { type: "string" },
    plaid_account_id: { type: "string" }, credit_limit: money, statement_day: { type: "integer" },
    payment_due_day: { type: "integer" }, aliases: { type: "array", items: { type: "string" } },
  }, ["name"], false),
  tool("update_account", "Update an account. Pass expected_updated_at from the row you read.", {
    id: uuid, expected_updated_at: { type: "string" }, name: { type: "string" }, type: { type: "string" },
    scope: { type: "string", enum: ["personal", "business"] }, institution: { type: "string" }, last4: { type: "string" },
    credit_limit: money, statement_day: { type: "integer" }, payment_due_day: { type: "integer" },
    aliases: { type: "array", items: { type: "string" } }, is_hidden: { type: "boolean" },
  }, ["id"], false),
  tool("archive_account", "Hide an account. It stays in the ledger and can be restored.", { id: uuid, expected_updated_at: { type: "string" } }, ["id"], false),
  tool("create_bill", "Create a bill. A recurring bill starts a new series unless series_id is supplied. To start a genuinely new bill after ending another series, create it with a new series ID or omit series_id.", {
    name: { type: "string" }, amount: money, due_day: day, account_id: uuid, recurrence_type: { type: "string" },
    series_id: { type: "string", description: "Existing series ID to add an occurrence to. Omit to start a new series for a recurring bill." },
    recurrence_interval: { type: "integer" }, category: { type: "string" }, notes: { type: "string" }, auto_pay: { type: "boolean" },
  }, ["name", "amount", "due_day"], false),
  tool("update_bill", "Update a bill. Pass expected_updated_at from the bill you read.", {
    id: uuid, expected_updated_at: { type: "string" }, name: { type: "string" }, amount: money, due_day: day,
    account_id: uuid, recurrence_type: { type: "string" }, recurrence_interval: { type: "integer" },
    category: { type: "string" }, notes: { type: "string" }, auto_pay: { type: "boolean" }, is_paid: { type: "boolean" },
    track_in_bitcoin: { type: "boolean" },
  }, ["id"], false),
  tool("mark_bill_paid", "Mark a bill paid or unpaid.", { id: uuid, is_paid: { type: "boolean" }, expected_updated_at: { type: "string" } }, ["id", "is_paid"], false),
  tool("delete_bill", "Confirm with the user before calling this. Permanently delete a bill. For a recurring bill, deletion_type is required: skip_occurrence skips only this occurrence, and end_series ends the series from this bill onward. When a loan is paid off, use end_series. Active loans must continue until paid off.", {
    id: uuid, expected_updated_at: { type: "string" },
    deletion_type: { type: "string", enum: ["skip_occurrence", "end_series"], description: "skip_occurrence deletes only this unpaid occurrence. end_series deletes this and later unpaid occurrences and stops the series, preserving paid history." },
    loan_paid_off: { type: "boolean", description: "Set to true when the loan is fully paid off. Requires deletion_type end_series." },
  }, ["id"], false),
  tool("create_income", "Create recurring or one-time income (a paycheck).", {
    name: { type: "string" }, amount: money, first_deposit_day: day, account_id: uuid,
    recurrence_type: { type: "string" }, recurrence_interval: { type: "integer" }, notes: { type: "string" },
  }, ["name", "amount", "first_deposit_day"], false),
  tool("update_income", "Update income. Pass expected_updated_at from the income row you read.", {
    id: uuid, expected_updated_at: { type: "string" }, name: { type: "string" }, amount: money,
    first_deposit_day: day, account_id: uuid, recurrence_type: { type: "string" },
    recurrence_interval: { type: "integer" }, notes: { type: "string" },
  }, ["id"], false),
  tool("delete_income", "Confirm with the user before calling this. Permanently delete one income schedule.", { id: uuid, expected_updated_at: { type: "string" } }, ["id"], false),
  tool("add_ledger_entry", "Add a ledger entry. Credits increase the balance. Debits decrease it. On a business account, omit is_business_expense to default it to true. sales_tax_amount is USD included in amount: 0 means exempt, omit or null when unknown.", {
    account_id: uuid, title: { type: "string" }, amount: money, entry_day: day, is_credit: { type: "boolean" },
    is_reconciled: { type: "boolean" }, category: { type: "string" }, notes: { type: "string" }, bill_id: uuid,
    fee_amount: money, ...ledgerFields,
  }, ["account_id", "title", "amount", "entry_day"], false),
  tool("update_ledger_entry", "Update a ledger entry. Pass expected_updated_at from the entry you read.", {
    id: uuid, expected_updated_at: { type: "string" }, title: { type: "string" }, amount: money, entry_day: day,
    is_credit: { type: "boolean" }, is_reconciled: { type: "boolean" }, category: { type: "string" },
    notes: { type: "string" }, fee_amount: money, ...ledgerFields,
  }, ["id"], false),
  tool("delete_ledger_entry", "Confirm with the user before calling this. Permanently delete one ledger entry.", { id: uuid, expected_updated_at: { type: "string" } }, ["id"], false),
  tool("create_category", "Create a category.", { name: { type: "string" }, color: { type: "string" }, is_default: { type: "boolean" } }, ["name"], false),
  tool("update_category", "Rename or recolor a category.", { id: uuid, name: { type: "string" }, color: { type: "string" }, expected_updated_at: { type: "string" } }, ["id"], false),
  tool("delete_category", "Confirm with the user before calling this. Delete a category.", { id: uuid }, ["id"], false),
  tool("bulk_recategorize", "Set category on every matching ledger entry.", {
    from_category: { type: "string" }, to_category: { type: "string" }, account_id: uuid,
  }, ["to_category"], false),
  tool("create_transfer", "Create a paired transfer. Both rows share transfer_group_id and kind transfer, so they count as zero spending.", {
    from_account_id: uuid, to_account_id: uuid, amount: money, entry_day: day, notes: { type: "string" },
  }, ["from_account_id", "to_account_id", "amount", "entry_day"], false),
  tool("record_card_payment", "Record a checking debit and the matching credit-card credit, both kind card_payment, so the payment is not counted as spending.", {
    from_account_id: uuid, card_account_id: uuid, amount: money, entry_day: day, notes: { type: "string" },
  }, ["from_account_id", "card_account_id", "amount", "entry_day"], false),
  tool("set_reconciled", "Mark ledger entries reconciled or not, in one call.", {
    ids: { type: "array", items: uuid }, is_reconciled: { type: "boolean" },
  }, ["ids", "is_reconciled"], false),
  tool("batch_upsert_ledger_entries", "Upsert ledger rows keyed on (account_id, external_id). dry_run writes nothing and returns would-insert, would-update, and fuzzy duplicates (same amount and normalized title within 3 days). A repeat with the same external_id updates in place. Each entry may include sales_tax_amount (USD included in amount; 0 = exempt, null = unknown). Omit sales_tax_amount to keep the stored value.", {
    entries: { type: "array", items: { type: "object" } }, dry_run: { type: "boolean" },
  }, ["entries"], false),
]

const writeNames = new Set(tools.filter((item) => !item.readOnly).map((item) => item.name))

function todayIn(timeZone: string): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date())
}

async function profileZone(env: Env, userId: string): Promise<string> {
  const rows = await userRest<Array<{ time_zone: string; projection_window_days: number }>>(
    env, userId, "profiles?select=time_zone,projection_window_days"
  )
  return rows[0]?.time_zone || "America/Chicago"
}

function num(value: unknown): number {
  const parsed = typeof value === "number" ? value : Number(value ?? 0)
  return Number.isFinite(parsed) ? parsed : 0
}

/** Null and a blank value stay unknown. Zero stays exempt. */
export function salesTaxForWrite(value: unknown): number | null {
  if (value === undefined || value === null || value === "") return null
  const parsed = typeof value === "number" ? value : Number(value)
  return Number.isFinite(parsed) ? parsed : null
}

interface BillRow {
  id: string
  series_id: string | null
  due_day: string | null
  recurrence_type: string | null
  is_paid: boolean
  updated_at: string
}

interface BillMarker {
  series_id: string | null
  bill_id: string | null
  due_day: string
  deletion_type: "skip_occurrence" | "end_series"
}

const billDeletionMessages: Record<string, string> = {
  BD001: "This bill was permanently deleted and cannot be restored. To start a genuinely new bill, use create_bill to create a new series with a new series ID.",
  BD002: "This occurrence was skipped and cannot be recreated or moved onto the skipped date. Choose another date, or use create_bill to start a genuinely new bill in a new series with a new series ID.",
  BD003: "This bill series has ended. It cannot generate or restore bills on or after its end date, and its recurrence cannot be turned back on. To start a genuinely new bill, use create_bill to create a new series with a new series ID.",
}

function billDeletionError(error: unknown): unknown {
  if (!(error instanceof Error)) return error
  let code = ""
  let message = error.message
  try {
    const parsed = JSON.parse(error.message) as { code?: string; message?: string }
    code = parsed.code ?? ""
    message = parsed.message ?? message
  } catch {
    // The response may be plain text.
  }
  if (!billDeletionMessages[code]) {
    code = message === "bill_deleted" ? "BD001"
      : message === "bill_occurrence_skipped" ? "BD002"
      : message === "bill_series_ended" ? "BD003" : ""
  }
  if (code) return new Error(billDeletionMessages[code])
  if (message === "bill_not_found") return new Error("Bill not found.")
  if (message === "paid_bill_preserved") {
    return new Error("This bill is paid and its payment history is preserved. To stop a recurring series, use delete_bill with deletion_type end_series.")
  }
  if (message === "stale_write") {
    return new Error("This bill changed since it was read. Fetch the bill again and retry with its current updated_at.")
  }
  return error
}

async function billWrite<T>(write: () => Promise<T>): Promise<T> {
  try {
    return await write()
  } catch (error) {
    throw billDeletionError(error)
  }
}

function billIdentities(billId: string | null, seriesId: string | null, markers: BillMarker[]): Set<string> {
  const ids = new Set<string>()
  const initial = seriesId ?? billId
  if (initial) ids.add(initial.toLowerCase())
  let changed = true
  while (changed) {
    changed = false
    for (const marker of markers) {
      const a = marker.series_id?.toLowerCase()
      const b = marker.bill_id?.toLowerCase()
      if ((a && ids.has(a)) || (b && ids.has(b))) {
        for (const id of [a, b]) {
          if (id && !ids.has(id)) {
            ids.add(id)
            changed = true
          }
        }
      }
    }
  }
  return ids
}

function checkBillMarkers(
  markers: BillMarker[],
  billId: string | null,
  seriesId: string | null,
  dueDay: string | null,
  recurrence: string | null,
  existing?: BillRow,
): void {
  const ids = billIdentities(billId, seriesId, markers)
  if (existing) {
    for (const id of billIdentities(existing.id, existing.series_id, markers)) ids.add(id)
  }
  const ordered = [...markers].sort((a, b) =>
    Number(b.deletion_type === "end_series") - Number(a.deletion_type === "end_series"))
  for (const marker of ordered) {
    const series = (marker.series_id ?? marker.bill_id)?.toLowerCase()
    const original = marker.bill_id?.toLowerCase()
    if (!(series && ids.has(series)) && !(original && ids.has(original))) continue
    if (marker.deletion_type === "end_series") {
      const ended = dueDay === null || dueDay >= marker.due_day
      const preserved = existing?.is_paid === true && existing.due_day === dueDay
      if ((ended && !(preserved && recurrence === "none")) || (!ended && recurrence !== "none")) {
        throw new Error(billDeletionMessages.BD003)
      }
    } else if (dueDay === null || dueDay === marker.due_day) {
      if (!(existing?.is_paid === true && existing.due_day === dueDay)) {
        throw new Error(billDeletionMessages.BD002)
      }
    }
  }
}

async function billMarkers(env: Env, userId: string): Promise<BillMarker[]> {
  return userRestAll<BillMarker>(
    env, userId,
    "bill_series_deletions?select=series_id,bill_id,due_day,deletion_type&order=id.asc",
  )
}

export async function callTool(env: Env, session: Session, name: string, args: Record<string, unknown>): Promise<unknown> {
  if (!allows(session.scopes, writeNames.has(name))) {
    throw new Error(writeNames.has(name) ? "This token is missing ledger:write." : "This token is missing ledger:read.")
  }
  const userId = session.userId
  const now = new Date().toISOString()

  switch (name) {
    case "whoami":
    case "sync_status": {
      const status = await userRpc<Record<string, unknown>>(env, userId, "sync_status", {})
      return { ...status, scopes: session.scopes }
    }
    case "list_accounts": {
      // public.list_accounts sums ledger_entries in SQL. A table select stops at 1,000 rows.
      const zone = typeof args.time_zone === "string" ? args.time_zone : await profileZone(env, userId)
      return userRpc(env, userId, "list_accounts", { p_time_zone: zone })
    }
    case "list_upcoming_bills": {
      const zone = typeof args.time_zone === "string" ? args.time_zone : await profileZone(env, userId)
      return userRestAll(env, userId, `bills?select=*&is_paid=eq.false&due_day=gte.${todayIn(zone)}&order=due_day.asc,id.asc`)
    }
    case "list_bills": {
      const filters = ["select=*"]
      if (typeof args.is_paid === "boolean") filters.push(`is_paid=eq.${args.is_paid}`)
      if (typeof args.account_id === "string") filters.push(`account_id=eq.${args.account_id}`)
      if (typeof args.start_day === "string") filters.push(`due_day=gte.${args.start_day}`)
      if (typeof args.end_day === "string") filters.push(`due_day=lt.${args.end_day}`)
      filters.push("order=due_day.asc,id.asc")
      return userRestAll(env, userId, `bills?${filters.join("&")}`)
    }
    case "get_bill":
      return userRest(env, userId, `bills?id=eq.${args.id}&select=*`)
    case "list_income": {
      const filter = typeof args.account_id === "string" ? `&account_id=eq.${args.account_id}` : ""
      return userRestAll(env, userId, `paychecks?select=*${filter}&order=name.asc,id.asc`)
    }
    case "list_transactions":
      return userRpc(env, userId, "list_transactions", { payload: args })
    case "spending_summary": {
      const payload = { ...args }
      if (typeof payload.time_zone !== "string") payload.time_zone = await profileZone(env, userId)
      return userRpc(env, userId, "spending_summary", { payload })
    }
    case "credit_card_report":
      return userRpc(env, userId, "credit_card_report", {
        p_month: args.month,
        p_scope: args.scope ?? null,
      })
    case "tax_expense_report":
      return userRpc(env, userId, "tax_expense_report", {
        p_year: args.year,
        p_include_untagged: args.include_untagged ?? true,
      })
    case "reconciliation_summary":
      return userRpc(env, userId, "reconciliation_summary", {
        p_account_id: args.account_id,
        p_statement_end_day: args.statement_end_day,
        p_statement_ending_balance: args.statement_ending_balance,
      })
    case "create_account":
      return userRest(env, userId, "accounts", {
        method: "POST",
        body: JSON.stringify({ ...args, user_id: userId, starting_balance: num(args.starting_balance), updated_at: now }),
      })
    case "update_account":
    case "archive_account": {
      const id = String(args.id)
      const patch: Record<string, unknown> = { updated_at: now }
      if (name === "archive_account") patch.is_hidden = true
      for (const key of ["name", "type", "scope", "institution", "last4", "credit_limit", "statement_day", "payment_due_day", "aliases", "is_hidden"]) {
        if (args[key] !== undefined && name === "update_account") patch[key] = args[key]
      }
      const expected = typeof args.expected_updated_at === "string" ? `&updated_at=eq.${encodeURIComponent(args.expected_updated_at)}` : ""
      return userRest(env, userId, `accounts?id=eq.${id}${expected}`, { method: "PATCH", body: JSON.stringify(patch) })
    }
    case "create_bill": {
      const recurrence = typeof args.recurrence_type === "string" ? args.recurrence_type : "none"
      let seriesId: string | null = recurrence !== "none" ? crypto.randomUUID() : null
      if (args.series_id !== undefined && args.series_id !== null) {
        if (typeof args.series_id !== "string" ||
            !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(args.series_id)) {
          throw new Error("series_id must be a UUID.")
        }
        seriesId = args.series_id
      }
      const billId = crypto.randomUUID()
      if (seriesId) {
        checkBillMarkers(
          await billMarkers(env, userId), billId, seriesId,
          typeof args.due_day === "string" ? args.due_day : null,
          args.recurrence_type === undefined ? "none" : String(args.recurrence_type),
        )
      }
      return billWrite(() => userRest(env, userId, "bills", {
        method: "POST",
        body: JSON.stringify({
          id: billId, series_id: seriesId,
          user_id: userId, name: args.name, amount: num(args.amount), due_day: args.due_day,
          due_date: typeof args.due_day === "string" ? `${args.due_day}T00:00:00Z` : null,
          account_id: args.account_id ?? null, recurrence_type: args.recurrence_type ?? "none",
          recurrence_interval: args.recurrence_interval ?? 0, category: args.category ?? null,
          notes: args.notes ?? null, auto_pay: args.auto_pay ?? false, updated_at: now,
        }),
      }))
    }
    case "update_bill":
    case "mark_bill_paid": {
      const patch: Record<string, unknown> = { updated_at: now }
      if (name === "mark_bill_paid") {
        patch.is_paid = args.is_paid === true
        patch.paid_date = args.is_paid === true ? now : null
      }
      for (const key of ["name", "due_day", "account_id", "recurrence_type", "recurrence_interval", "category", "notes", "auto_pay", "is_paid", "track_in_bitcoin"]) {
        if (args[key] !== undefined && name === "update_bill") patch[key] = key === "amount" ? num(args[key]) : args[key]
      }
      if (args.amount !== undefined && name === "update_bill") patch.amount = num(args.amount)
      const expected = typeof args.expected_updated_at === "string" ? `&updated_at=eq.${encodeURIComponent(args.expected_updated_at)}` : ""
      const billId = encodeURIComponent(String(args.id))
      if (name === "update_bill") {
        const rows = await userRest<BillRow[]>(
          env, userId, `bills?id=eq.${billId}&select=id,series_id,due_day,recurrence_type,is_paid,updated_at`,
        )
        const bill = rows[0]
        if (!bill) {
          const deleted = await userRest<Array<{ id: string }>>(
            env, userId, `deletions?id=eq.${billId}&entity=eq.bill&select=id`,
          )
          if (deleted.length) throw new Error(billDeletionMessages.BD001)
          throw new Error("Bill not found.")
        }
        const dueDay = args.due_day !== undefined ? (args.due_day === null ? null : String(args.due_day)) : bill.due_day
        const recurrence = args.recurrence_type !== undefined
          ? (args.recurrence_type === null ? null : String(args.recurrence_type))
          : bill.recurrence_type
        const resulting = args.is_paid === false ? { ...bill, is_paid: false } : bill
        checkBillMarkers(await billMarkers(env, userId), bill.id, bill.series_id, dueDay, recurrence, resulting)
      }
      return billWrite(() => userRest(env, userId, `bills?id=eq.${billId}${expected}`, { method: "PATCH", body: JSON.stringify(patch) }))
    }
    case "delete_bill": {
      const choice = args.deletion_type
      if (choice !== undefined && choice !== "skip_occurrence" && choice !== "end_series") {
        throw new Error("deletion_type must be skip_occurrence or end_series.")
      }
      if (args.loan_paid_off !== undefined && typeof args.loan_paid_off !== "boolean") {
        throw new Error("loan_paid_off must be a boolean.")
      }
      if (args.loan_paid_off === true && choice !== "end_series") {
        throw new Error("A paid-off loan requires deletion_type end_series to stop all future bills.")
      }
      const billId = encodeURIComponent(String(args.id))
      const rows = await userRest<BillRow[]>(
        env, userId, `bills?id=eq.${billId}&select=id,series_id,due_day,recurrence_type,is_paid,updated_at`,
      )
      const bill = rows[0]
      if (!bill) throw new Error("Bill not found.")
      const recurring = (bill.recurrence_type !== null && bill.recurrence_type !== "none") || bill.series_id !== null
      if (recurring && choice === undefined) {
        throw new Error("Choose how to delete this recurring bill: set deletion_type to skip_occurrence to skip only this occurrence, or end_series to end the series. Use end_series when a loan is paid off.")
      }
      const action = choice ?? "skip_occurrence"
      if (action === "skip_occurrence" && bill.is_paid) {
        throw billDeletionError(new Error("paid_bill_preserved"))
      }
      // Pin the write to the bill that was read, so a concurrent change cannot
      // turn a one-time deletion into deletion of a recurring bill.
      const expected = typeof args.expected_updated_at === "string" ? args.expected_updated_at : bill.updated_at
      return billWrite(() => userRpc(
        env, userId,
        action === "end_series" ? "end_bill_series" : "skip_bill_occurrence",
        { p_bill_id: bill.id, p_expected_updated_at: expected },
      ))
    }
    case "create_income":
      return userRest(env, userId, "paychecks", {
        method: "POST",
        body: JSON.stringify({
          user_id: userId, name: args.name, amount: num(args.amount), first_deposit_day: args.first_deposit_day,
          account_id: args.account_id ?? null, recurrence_type: args.recurrence_type ?? "monthly",
          recurrence_interval: args.recurrence_interval ?? 1, notes: args.notes ?? null, updated_at: now,
        }),
      })
    case "update_income": {
      const patch: Record<string, unknown> = { updated_at: now }
      for (const key of ["name", "first_deposit_day", "account_id", "recurrence_type", "recurrence_interval", "notes"]) {
        if (args[key] !== undefined) patch[key] = args[key]
      }
      if (args.amount !== undefined) patch.amount = num(args.amount)
      const expected = typeof args.expected_updated_at === "string" ? `&updated_at=eq.${encodeURIComponent(args.expected_updated_at)}` : ""
      return userRest(env, userId, `paychecks?id=eq.${args.id}${expected}`, { method: "PATCH", body: JSON.stringify(patch) })
    }
    case "delete_income":
      return userRest(env, userId, `paychecks?id=eq.${args.id}`, { method: "DELETE" })
    case "add_ledger_entry": {
      const accountId = String(args.account_id)
      let business = args.is_business_expense
      if (business === undefined) {
        const accounts = await userRest<Array<{ scope: string }>>(env, userId, `accounts?id=eq.${accountId}&select=scope`)
        business = accounts[0]?.scope === "business"
      }
      return userRest(env, userId, "ledger_entries", {
        method: "POST",
        body: JSON.stringify({
          user_id: userId,
          account_id: accountId,
          title: args.title,
          amount: num(args.amount),
          entry_day: args.entry_day,
          entry_date: `${args.entry_day}T00:00:00Z`,
          is_credit: args.is_credit ?? false,
          is_reconciled: args.is_reconciled ?? false,
          category: args.category ?? null,
          notes: args.notes ?? null,
          bill_id: args.bill_id ?? null,
          fee_amount: num(args.fee_amount),
          sales_tax_amount: salesTaxForWrite(args.sales_tax_amount),
          merchant_name: args.merchant_name ?? null,
          kind: args.kind ?? "spend",
          external_id: args.external_id ?? null,
          source: args.source ?? "mcp",
          transfer_group_id: args.transfer_group_id ?? null,
          is_business_expense: business,
          tax_category: args.tax_category ?? null,
          receipt_note: args.receipt_note ?? null,
          btc_amount: args.btc_amount ?? null,
          usd_amount: args.usd_amount ?? null,
          btc_price_at_transaction: args.btc_price_at_transaction ?? null,
          pending: args.pending ?? false,
          import_batch_id: args.import_batch_id ?? null,
          entry_type: args.is_credit ? "credit" : "debit",
          updated_at: now,
        }),
      })
    }
    case "update_ledger_entry": {
      const patch: Record<string, unknown> = { updated_at: now }
      for (const key of ["title", "entry_day", "is_credit", "is_reconciled", "category", "notes", "merchant_name", "kind", "external_id", "source", "transfer_group_id", "is_business_expense", "tax_category", "receipt_note", "pending", "btc_amount", "usd_amount", "btc_price_at_transaction"]) {
        if (args[key] !== undefined) patch[key] = args[key]
      }
      if (args.amount !== undefined) patch.amount = num(args.amount)
      if (args.fee_amount !== undefined) patch.fee_amount = num(args.fee_amount)
      if (args.sales_tax_amount !== undefined) patch.sales_tax_amount = salesTaxForWrite(args.sales_tax_amount)
      if (typeof args.entry_day === "string") patch.entry_date = `${args.entry_day}T00:00:00Z`
      const expected = typeof args.expected_updated_at === "string" ? `&updated_at=eq.${encodeURIComponent(args.expected_updated_at)}` : ""
      return userRest(env, userId, `ledger_entries?id=eq.${args.id}${expected}`, { method: "PATCH", body: JSON.stringify(patch) })
    }
    case "delete_ledger_entry":
      return userRest(env, userId, `ledger_entries?id=eq.${args.id}`, { method: "DELETE" })
    case "create_category":
      return userRest(env, userId, "categories", {
        method: "POST",
        body: JSON.stringify({ user_id: userId, name: args.name, color: args.color ?? null, is_default: args.is_default ?? false, updated_at: now }),
      })
    case "update_category": {
      const patch: Record<string, unknown> = { updated_at: now }
      if (args.name !== undefined) patch.name = args.name
      if (args.color !== undefined) patch.color = args.color
      const expected = typeof args.expected_updated_at === "string" ? `&updated_at=eq.${encodeURIComponent(args.expected_updated_at)}` : ""
      return userRest(env, userId, `categories?id=eq.${args.id}${expected}`, { method: "PATCH", body: JSON.stringify(patch) })
    }
    case "delete_category":
      return userRest(env, userId, `categories?id=eq.${args.id}`, { method: "DELETE" })
    case "bulk_recategorize": {
      const filters = [`category=eq.${encodeURIComponent(String(args.from_category ?? ""))}`]
      if (typeof args.account_id === "string") filters.push(`account_id=eq.${args.account_id}`)
      return userRest(env, userId, `ledger_entries?${filters.join("&")}`, {
        method: "PATCH",
        body: JSON.stringify({ category: args.to_category, updated_at: now }),
      })
    }
    case "create_transfer":
      return userRpc(env, userId, "create_transfer", {
        p_from_account: args.from_account_id,
        p_to_account: args.to_account_id,
        p_amount: num(args.amount),
        p_entry_day: args.entry_day,
        p_notes: args.notes ?? null,
      })
    case "record_card_payment":
      return userRpc(env, userId, "record_card_payment", {
        p_from_account: args.from_account_id,
        p_card_account: args.card_account_id,
        p_amount: num(args.amount),
        p_entry_day: args.entry_day,
        p_notes: args.notes ?? null,
      })
    case "set_reconciled":
      return userRpc(env, userId, "set_reconciled", { p_ids: args.ids, p_is_reconciled: args.is_reconciled })
    case "batch_upsert_ledger_entries":
      return userRpc(env, userId, "batch_upsert_ledger_entries", {
        p_entries: args.entries,
        p_dry_run: args.dry_run ?? false,
      })
    default:
      throw new Error(`Unknown tool ${name}`)
  }
}

export function toolListPayload() {
  return tools.map((item) => ({
    name: item.name,
    description: item.description,
    inputSchema: item.inputSchema,
    annotations: {
      readOnlyHint: item.readOnly,
      destructiveHint: item.name.startsWith("delete_"),
      idempotentHint: item.readOnly || item.name === "batch_upsert_ledger_entries" || item.name === "set_reconciled",
    },
  }))
}
