/** หมวดค่าใช้จ่ายตายตัว — ต้องตรงกับ _finance_expense_categories() ใน migration 0008 */
export const EXPENSE_CATEGORIES = [
  "ต้นทุนวัตถุดิบ", "ค่าแรง", "ค่าเช่า", "ค่าน้ำไฟ", "ค่าอุปกรณ์", "ค่าของใช้สิ้นเปลือง", "ค่าส่งของ", "ค่าการตลาด", "อื่นๆ",
] as const;

/** ประเภทรายการบัญชีธนาคาร: ทิศทางเงินกำหนดตายตัวยกเว้น pending/adjustment */
export const ENTRY_KINDS: { kind: string; label: string; direction: "in" | "out" | "both"; needsNote: boolean }[] = [
  { kind: "expense", label: "ค่าใช้จ่าย", direction: "out", needsNote: false },
  { kind: "capital", label: "เงินลงทุน (ตู้/โต๊ะ ฯลฯ)", direction: "out", needsNote: true },
  { kind: "owner_in", label: "เจ้าของใส่เงินเข้าร้าน", direction: "in", needsNote: true },
  { kind: "owner_out", label: "เจ้าของเบิก/คืนเงิน", direction: "out", needsNote: true },
  { kind: "deposit", label: "ฝากเงินสดเข้าบัญชี", direction: "in", needsNote: false },
  { kind: "other_in", label: "รายรับอื่น", direction: "in", needsNote: true },
  { kind: "other_out", label: "รายจ่ายอื่น (ไม่ใช่ค่าใช้จ่ายร้าน)", direction: "out", needsNote: true },
  { kind: "pending", label: "รอตรวจสอบ", direction: "both", needsNote: true },
  { kind: "adjustment", label: "ปรับให้ตรงธนาคาร", direction: "both", needsNote: true },
  { kind: "opening", label: "ยอดยกมา", direction: "in", needsNote: false },
];
export const KIND_LABEL: Record<string, string> = Object.fromEntries(ENTRY_KINDS.map((k) => [k.kind, k.label]));

export interface FinanceSummary {
  from: string; to: string;
  sales: { gross_satang: number; discounts_satang: number; order_count: number; cash_sales_satang: number; transfer_sales_satang: number; cash_refunds_satang: number; transfer_refunds_satang: number };
  expenses_by_category: { category: string; amount_satang: number }[];
  other: { expense_total_satang: number; capital_satang: number; owner_net_in_satang: number; deposit_satang: number; other_net_in_satang: number; unclassified_satang: number; unclassified_count: number; pending_satang: number; pending_count: number };
  cash: { sales_satang: number; refunds_satang: number; movements_net_out_satang: number };
  bank: { opening_satang: number; closing_satang: number; transfer_sales_satang: number; transfer_refunds_satang: number; other_net_out_satang: number } | null;
  balance_checks: { check_date: string; actual_bank_satang: number; system_bank_satang: number; note: string | null; created_at: string }[];
}

export interface FinanceEntry {
  id: string; branch_id: string | null; entry_date: string; direction: "in" | "out"; kind: string; category: string | null;
  amount_satang: number; note: string | null; reverses_id: string | null; created_at: string;
}

/** YYYY-MM → วันแรกของเดือน (ค่าที่ไม่ถูกต้องคืน null) */
export function monthStart(m: string | undefined): string | null {
  return m && /^\d{4}-(0[1-9]|1[0-2])$/.test(m) ? `${m}-01` : null;
}

export interface DailyRow { date: string; net_sales_satang: number; cash_sales_satang: number; transfer_sales_satang: number; expense_satang: number; capital_satang: number }

/** "2026-12" → "2026-11" */
export function prevMonth(m: string): string {
  const [y, mo] = m.split("-").map(Number);
  return mo === 1 ? `${y - 1}-12` : `${y}-${String(mo - 1).padStart(2, "0")}`;
}

/** ยอดขายสุทธิ (หลังส่วนลดและคืนเงิน) จากสรุปเดือน */
export function netSales(s: FinanceSummary): number {
  return s.sales.gross_satang - s.sales.discounts_satang - s.sales.cash_refunds_satang - s.sales.transfer_refunds_satang;
}
