/** Mirrors private.spending_contribution and the card-report net label. Postgres is authoritative. */

export type LedgerKind =
  | "spend"
  | "income"
  | "transfer"
  | "card_payment"
  | "fee"
  | "refund"
  | "adjustment"

export function spendingContribution(kind: string, amount: number, fee = 0): number {
  const base = Math.abs(amount)
  if (kind === "refund") return -base
  if (kind === "spend") return base + Math.abs(fee)
  if (kind === "fee") return base
  return 0
}

export function spendingTotal(
  rows: Array<{ kind: string; amount: number; fee?: number }>
): number {
  return rows.reduce((sum, row) => sum + spendingContribution(row.kind, row.amount, row.fee ?? 0), 0)
}

export function moneyText(amount: number): string {
  const sign = amount < 0 ? "-" : ""
  return `${sign}$${Math.abs(amount).toFixed(2)}`
}

export function cardNetLabel(spent: number, paid: number): string {
  if (spent >= paid) {
    return `Spent ${moneyText(spent)} vs. Paid ${moneyText(paid)} → +${moneyText(spent - paid)} added`
  }
  return `Spent ${moneyText(spent)} vs. Paid ${moneyText(paid)} → -${moneyText(paid - spent)} paid down`
}

export function normalizeTitle(title: string): string {
  return title
    .toLowerCase()
    .split(/[^a-z0-9]+/)
    .filter((part) => part.length > 0)
    .join(" ")
}
