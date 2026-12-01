import { requirePermission } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { addDays, bangkokToday, formatDateTime, isIsoDate } from "@/lib/time";
import { formatBaht } from "@/lib/money";
import { friendlyError } from "@/lib/errors";
import { DateFilter, PageBody, PageHeader } from "@/components/date-filter";
import { Badge, Notice } from "@/components/ui";
import type { Branch, Discount } from "@/types/db";
import { ApprovalIssuer } from "./approval-issuer";
import { ReviewList, type PendingReview } from "./review-list";

export const dynamic = "force-dynamic";

interface AnomalyRow {
  employee_id: string; name: string; role: string; branch_id: string | null; orders: number; gross_satang: number; discounts_satang: number;
  refund_count: number; refund_satang: number; cash_out_satang: number; variance_shifts: number; variance_satang: number; flags: string[];
}
interface Anomaly { rules: { variance_tolerance_satang: number }; employees: AnomalyRow[]; pending_reviews: PendingReview[] }

const FLAG_LABEL: Record<string, string> = {
  discount_heavy: "ส่วนลดสูงกว่าปกติ", refund_heavy: "คืนเงินบ่อย/สูง", cash_out_heavy: "เงินสดออกสูง", variance: "ปิดกะเงินไม่ตรง",
};

export default async function AuditPage({ searchParams }: { searchParams: Promise<{ from?: string; to?: string; branch?: string }> }) {
  const me = await requirePermission("audit");
  const sp = await searchParams;
  const today = bangkokToday();
  const from = isIsoDate(sp.from) ? sp.from : addDays(today, -6);
  const to = isIsoDate(sp.to) && sp.to >= from ? sp.to : today;
  const supabase = await createClient();
  const [br, disc] = await Promise.all([
    supabase.from("branches").select("id,code,name,active").order("created_at"),
    supabase.from("discounts").select("id,name,kind,value,active,requires_approval").eq("active", true).order("name"),
  ]);
  const branches = (br.data as Branch[] | null) ?? [];
  const branch = me.role === "owner" && branches.some((b) => b.id === sp.branch) ? sp.branch : undefined;
  const { data, error } = await supabase.rpc("anomaly_report", { p_from: from, p_to: to, p_branch: branch ?? null });
  const r = data as Anomaly | null;
  const nameOf = (id: string | null) => branches.find((b) => b.id === id)?.name ?? "-";
  const b = formatBaht;

  return (
    <PageBody>
      <PageHeader title="ตรวจสอบการเงิน" subtitle="คิวตรวจผลต่างเงินสด รหัสอนุมัติส่วนลด และสัญญาณความผิดปกติของพนักงาน" />
      {error && <Notice tone="error">{friendlyError(error.message)}</Notice>}

      <section className="space-y-2">
        <h2 className="font-semibold">รอตรวจสอบผลต่างเงินสด {r && r.pending_reviews.length > 0 && <Badge tone="unpaid">{r.pending_reviews.length}</Badge>}</h2>
        <ReviewList items={(r?.pending_reviews ?? []).map((x) => ({ ...x, branch_name: nameOf(x.branch_id) }))} meId={me.id} isOwner={me.role === "owner"} />
      </section>

      <section className="space-y-2">
        <h2 className="font-semibold">ออกรหัสอนุมัติส่วนลด</h2>
        <ApprovalIssuer
          discounts={((disc.data as Discount[] | null) ?? []).filter((d) => d.requires_approval)}
          branches={me.role === "owner" ? branches.filter((x) => x.active) : null}
        />
      </section>

      <section className="space-y-2">
        <h2 className="font-semibold">รายงานความผิดปกติต่อพนักงาน</h2>
        <DateFilter action="/audit" from={from} to={to} branches={me.role === "owner" ? branches : undefined} branch={branch}
          presets={[{ label: "7 วัน", from: addDays(today, -6), to: today }, { label: "30 วัน", from: addDays(today, -29), to: today }]} />
        <Notice tone="info">เป็น “สัญญาณให้ตรวจ” จากกฎคงที่ (ส่วนลด ≥ 10% ของยอดและสูงกว่าค่าเฉลี่ยสาขา 2 เท่า · คืนเงิน ≥ 3 ครั้งหรือ ≥ 5% · เงินสดออก ≥ 5% · ปิดกะเงินไม่ตรงเกินเกณฑ์) ไม่ใช่ข้อสรุปว่าทุจริต</Notice>
        <div className="glass overflow-x-auto rounded-2xl p-2">
          <table className="w-full min-w-[760px] text-left text-sm">
            <thead className="text-xs text-stone-500">
              <tr><th className="px-2 py-1.5">พนักงาน</th><th className="px-2 text-right">ออเดอร์</th><th className="px-2 text-right">ยอดขาย</th><th className="px-2 text-right">ส่วนลด</th>
                <th className="px-2 text-right">คืนเงิน</th><th className="px-2 text-right">เงินสดออก</th><th className="px-2 text-right">ผลต่างเงินสด</th><th className="px-2">สัญญาณ</th></tr>
            </thead>
            <tbody className="divide-y divide-stone-200/70">
              {(r?.employees ?? []).length === 0 ? <tr><td colSpan={8} className="px-2 py-4 text-center text-stone-500">ไม่มีข้อมูลในช่วงนี้</td></tr> :
                r!.employees.map((e) => (
                  <tr key={e.employee_id}>
                    <td className="px-2 py-2"><div className="font-medium">{e.name}</div><div className="text-xs text-stone-500">{nameOf(e.branch_id)}</div></td>
                    <td className="tnum px-2 text-right">{e.orders}</td>
                    <td className="tnum px-2 text-right">{b(e.gross_satang)}</td>
                    <td className="tnum px-2 text-right">{b(e.discounts_satang)}</td>
                    <td className="tnum px-2 text-right">{e.refund_count} · {b(e.refund_satang)}</td>
                    <td className="tnum px-2 text-right">{b(e.cash_out_satang)}</td>
                    <td className="tnum px-2 text-right">{e.variance_shifts > 0 ? `${e.variance_shifts} กะ · ${e.variance_satang > 0 ? "+" : ""}${b(e.variance_satang)}` : "-"}</td>
                    <td className="px-2">{e.flags.length === 0 ? <span className="text-stone-400">-</span> : <div className="flex flex-wrap gap-1">{e.flags.map((f) => <Badge key={f} tone="unpaid">{FLAG_LABEL[f] ?? f}</Badge>)}</div>}</td>
                  </tr>
                ))}
            </tbody>
          </table>
        </div>
        <p className="text-xs text-stone-500">ช่วง {from} – {to} · เกณฑ์ผลต่างเงินสด {b(r?.rules.variance_tolerance_satang ?? 0)} · สร้างเมื่อ {formatDateTime(new Date().toISOString())}</p>
      </section>
    </PageBody>
  );
}
