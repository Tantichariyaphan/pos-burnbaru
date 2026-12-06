import type { SupabaseClient } from "@supabase/supabase-js";
import type { ShiftSummary } from "@/lib/shift";
import type { CashMovement } from "@/types/db";

export interface ShiftDetail {
  id: string; branch_id: string; branch_name: string; register_name: string; opened_by_name: string;
  opened_at: string; closed_at: string | null; status: "open" | "closed"; opening_cash_satang: number;
  summary: ShiftSummary | null; movements: CashMovement[]; employee_names: Record<string, string>;
}

interface ShiftRow { id: string; branch_id: string; register_id: string; opened_by: string; opened_at: string; closed_at: string | null; status: "open" | "closed"; opening_cash_satang: number }

/** รวมรายละเอียดกะ (สรุป + รายการเงินเข้า-ออก) ให้เจ้าของ/ผู้จัดการดูได้ในที่เดียว — ฐานข้อมูลคุมสิทธิ์/สาขาอยู่แล้ว */
export async function loadShiftDetails(supabase: SupabaseClient, shiftIds: string[]): Promise<ShiftDetail[]> {
  if (shiftIds.length === 0) return [];
  const { data: sh } = await supabase.from("shifts")
    .select("id,branch_id,register_id,opened_by,opened_at,closed_at,status,opening_cash_satang").in("id", shiftIds).order("opened_at");
  const shifts = (sh as ShiftRow[] | null) ?? [];
  const [{ data: br }, { data: rg }, { data: em }, { data: mv }] = await Promise.all([
    supabase.from("branches").select("id,name"),
    supabase.from("registers").select("id,name"),
    supabase.from("employees").select("id,name"),
    supabase.from("cash_movements")
      .select("id,shift_id,direction,channel,amount_satang,category,note,employee_id,reverses_id,created_at")
      .in("shift_id", shiftIds).order("created_at", { ascending: true }).limit(1000),
  ]);
  const bn = new Map(((br as { id: string; name: string }[] | null) ?? []).map((x) => [x.id, x.name]));
  const rn = new Map(((rg as { id: string; name: string }[] | null) ?? []).map((x) => [x.id, x.name]));
  const names: Record<string, string> = {};
  ((em as { id: string; name: string }[] | null) ?? []).forEach((e) => { names[e.id] = e.name; });
  const movements = (mv as CashMovement[] | null) ?? [];
  const summaries = await Promise.all(shifts.map(async (s) => {
    const { data } = await supabase.rpc("get_shift_summary", { p_shift_id: s.id });
    return (data as ShiftSummary | null) ?? null;
  }));
  return shifts.map((s, i) => ({
    id: s.id, branch_id: s.branch_id, branch_name: bn.get(s.branch_id) ?? "-", register_name: rn.get(s.register_id) ?? "-",
    opened_by_name: names[s.opened_by] ?? "-", opened_at: s.opened_at, closed_at: s.closed_at, status: s.status,
    opening_cash_satang: s.opening_cash_satang, summary: summaries[i],
    movements: movements.filter((m) => m.shift_id === s.id), employee_names: names,
  }));
}

/** รายการที่หน้าตาเหมือนกันทุกอย่าง (ทิศทาง/ช่องทาง/จำนวน/เหตุผล) ภายใน 10 นาที และยังไม่ถูกกลับรายการ — น่าจะกดซ้ำ */
export function suspectDuplicates(movements: CashMovement[]): Set<string> {
  const reversed = new Set(movements.filter((m) => m.reverses_id).map((m) => m.reverses_id as string));
  const live = movements.filter((m) => !m.reverses_id && !reversed.has(m.id));
  const out = new Set<string>();
  for (let i = 0; i < live.length; i++) for (let j = i + 1; j < live.length; j++) {
    const a = live[i], b = live[j];
    if (a.direction === b.direction && a.channel === b.channel && a.amount_satang === b.amount_satang && a.category === b.category
      && Math.abs(new Date(a.created_at).getTime() - new Date(b.created_at).getTime()) <= 10 * 60_000) { out.add(a.id); out.add(b.id); }
  }
  return out;
}
