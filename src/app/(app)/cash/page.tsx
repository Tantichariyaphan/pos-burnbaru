import { requirePermission } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { addDays, bangkokToday, isIsoDate } from "@/lib/time";
import { can } from "@/lib/roles";
import { DateFilter, PageBody, PageHeader } from "@/components/date-filter";
import { Notice } from "@/components/ui";
import type { CashMovement, Employee, Shift } from "@/types/db";
import { ShiftLedger } from "@/components/shift-ledger";
import { loadShiftDetails } from "@/lib/shift-detail";
import { CashForm } from "./cash-form";
import { MovementList } from "./movement-list";

export const dynamic = "force-dynamic";

export default async function CashPage({ searchParams }: { searchParams: Promise<{ from?: string; to?: string }> }) {
  const emp = await requirePermission("cash");
  const sp = await searchParams;
  const today = bangkokToday();
  const isCashier = emp.role === "cashier";
  const from = !isCashier && isIsoDate(sp.from) ? sp.from : today;
  const to = !isCashier && isIsoDate(sp.to) && sp.to >= from ? sp.to : from;

  const supabase = await createClient();
  const { data: br } = emp.role === "owner" ? await supabase.from("branches").select("id,name").eq("active", true).order("created_at") : { data: null };
  // กะที่เปิดอยู่ "ทุกสาขาที่มองเห็น" (เจ้าของเห็นหลายสาขา — แสดงทีละสาขา ไม่เลือกกะแรกที่เจอ)
  const { data: shiftRows } = await supabase.from("shifts").select("id,branch_id,opened_at,opening_cash_satang").eq("status", "open").order("opened_at");
  const openShifts = (shiftRows as (Pick<Shift, "id" | "opened_at" | "opening_cash_satang"> & { branch_id: string })[] | null) ?? [];
  const details = isCashier ? [] : await loadShiftDetails(supabase, openShifts.map((x) => x.id));

  // ช่วงเวลาตามเขตเวลากรุงเทพ (UTC+7)
  const { data: mv, error } = await supabase.from("cash_movements")
    .select("id,shift_id,direction,channel,amount_satang,category,note,employee_id,reverses_id,created_at")
    .gte("created_at", `${from}T00:00:00+07:00`).lt("created_at", `${addDays(to, 1)}T00:00:00+07:00`)
    .order("created_at", { ascending: false }).limit(500);
  const movements = (mv as CashMovement[]) ?? [];
  const { data: emps } = await supabase.from("employees").select("id,name");
  const names: Record<string, string> = {};
  (emps as Pick<Employee, "id" | "name">[] | null)?.forEach((e) => { names[e.id] = e.name; });
  names[emp.id] = emp.name;
  const reversed = new Set(movements.filter((m) => m.reverses_id).map((m) => m.reverses_id as string));

  return (
    <PageBody>
      <PageHeader title="เงินเข้า-ออก" subtitle="บันทึกเงินที่เข้า/ออกจากร้าน — รายจ่ายไม่นับเป็นยอดขาย" />
      {openShifts.length === 0 && <Notice tone="warn">ยังไม่เปิดกะ — บันทึกได้เฉพาะรายการ “โอนเงิน” (รายการเงินสดต้องเปิดกะก่อนที่หน้า POS)</Notice>}
      {details.map((d) => <ShiftLedger key={d.id} d={d} defaultOpen />)}
      <CashForm recent={movements.filter((m) => !m.reverses_id).slice(0, 30).map((m) => ({ shift_id: m.shift_id, direction: m.direction, channel: m.channel, amount_satang: m.amount_satang, category: m.category, created_at: m.created_at }))} shifts={openShifts.map((s) => ({ id: s.id, branch_id: s.branch_id }))} branches={(br as { id: string; name: string }[] | null) ?? null} />
      {!isCashier && <DateFilter action="/cash" from={from} to={to} presets={[{ label: "วันนี้", from: today, to: today }, { label: "7 วัน", from: addDays(today, -6), to: today }]} />}
      {error && <Notice tone="error">โหลดรายการไม่สำเร็จ: {error.message}</Notice>}
      <MovementList movements={movements} names={names} reversed={Array.from(reversed)} canReverse={can(emp.role, "cash.reverse")} />
    </PageBody>
  );
}
