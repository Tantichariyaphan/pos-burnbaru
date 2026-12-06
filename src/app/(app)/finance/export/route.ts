import { NextResponse } from "next/server";
import { getEmployee } from "@/lib/auth";
import { can } from "@/lib/roles";
import { createClient } from "@/lib/supabase/server";
import { KIND_LABEL, monthStart, type FinanceEntry } from "@/lib/finance";

export const dynamic = "force-dynamic";

/** กันสูตรใน Excel (=,+,-,@) และอัญประกาศ */
function cell(v: string | number): string {
  let s = String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = "'" + s;
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

/** GET /finance/export?month=YYYY-MM[&branch=uuid] — CSV รายรับ-รายจ่ายทั้งเดือน (เจ้าของเท่านั้น) */
export async function GET(req: Request) {
  const emp = await getEmployee();
  if (!emp || !can(emp.role, "finance")) return NextResponse.json({ success: false, error: "PERMISSION_DENIED", code: "PERMISSION_DENIED", message: "ไม่มีสิทธิ์" }, { status: 403 });
  const url = new URL(req.url);
  const month = url.searchParams.get("month") ?? "";
  const from = monthStart(month);
  if (!from) return NextResponse.json({ success: false, error: "VALIDATION_FAILED", code: "VALIDATION_FAILED", message: "เดือนไม่ถูกต้อง" }, { status: 400 });
  const branch = url.searchParams.get("branch");
  const branchId = branch && /^[0-9a-f-]{36}$/i.test(branch) ? branch : null;

  const supabase = await createClient();
  const nextMonth = (() => { const [y, m] = month.split("-").map(Number); return m === 12 ? `${y + 1}-01-01` : `${y}-${String(m + 1).padStart(2, "0")}-01`; })();

  let entQ = supabase.from("finance_entries").select("id,branch_id,entry_date,direction,kind,category,amount_satang,note,reverses_id,created_at")
    .gte("entry_date", from).lt("entry_date", nextMonth).order("entry_date");
  let mvQ = supabase.from("cash_movements").select("direction,channel,amount_satang,category,note,created_at,reverses_id")
    .gte("created_at", `${from}T00:00:00+07:00`).lt("created_at", `${nextMonth}T00:00:00+07:00`).order("created_at");
  if (branchId) { entQ = entQ.eq("branch_id", branchId); mvQ = mvQ.eq("branch_id", branchId); }
  const [ent, mv, daily, br] = await Promise.all([
    entQ, mvQ, supabase.rpc("finance_daily", { p_month: from, p_branch: branchId }), supabase.from("branches").select("id,name"),
  ]);
  if (ent.error || mv.error || daily.error) return NextResponse.json({ success: false, error: "DATABASE_ERROR", code: "DATABASE_ERROR", message: "โหลดข้อมูลไม่สำเร็จ" }, { status: 500 });
  const bn = new Map(((br.data as { id: string; name: string }[] | null) ?? []).map((b) => [b.id, b.name]));

  const baht = (satang: number) => (satang / 100).toFixed(2);
  const bkkDate = (iso: string) => new Date(iso).toLocaleDateString("sv-SE", { timeZone: "Asia/Bangkok" });
  const rows: (string | number)[][] = [["วันที่", "แหล่งที่มา", "ประเภท", "หมวด/เหตุผล", "ทิศทาง", "ช่องทาง", "จำนวนเงิน(บาท)", "สาขา", "หมายเหตุ"]];
  for (const d of (daily.data as { date: string; net_sales_satang: number; cash_sales_satang: number; transfer_sales_satang: number }[]) ?? []) {
    if (d.net_sales_satang !== 0) rows.push([d.date, "ยอดขาย POS", "ยอดขายสุทธิ", "", "เข้า", `เงินสด ${baht(d.cash_sales_satang)} / โอน ${baht(d.transfer_sales_satang)}`, baht(d.net_sales_satang), "", ""]);
  }
  for (const m of (mv.data as { direction: "in" | "out"; channel: string; amount_satang: number; category: string; note: string | null; created_at: string; reverses_id: string | null }[]) ?? []) {
    rows.push([bkkDate(m.created_at), "เงินเข้า-ออก (POS)", m.reverses_id ? "กลับรายการ" : "เงินเข้า-ออก", m.category, m.direction === "in" ? "เข้า" : "ออก", m.channel === "cash" ? "เงินสด" : "โอน", baht(m.amount_satang), "", m.note ?? ""]);
  }
  for (const e of (ent.data as FinanceEntry[]) ?? []) {
    rows.push([e.entry_date, "บัญชีธนาคาร", KIND_LABEL[e.kind] ?? e.kind, e.category ?? "", e.direction === "in" ? "เข้า" : "ออก", "บัญชี", baht(e.amount_satang), e.branch_id ? bn.get(e.branch_id) ?? "" : "ส่วนกลาง", e.note ?? ""]);
  }
  const body = "﻿" + rows.map((r) => r.map(cell).join(",")).join("\r\n") + "\r\n";
  return new NextResponse(body, { headers: { "Content-Type": "text/csv; charset=utf-8", "Content-Disposition": `attachment; filename="finance-${month}.csv"`, "Cache-Control": "no-store" } });
}
