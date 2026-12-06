import { requirePermission } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { bangkokToday, formatDate } from "@/lib/time";
import { formatBaht } from "@/lib/money";
import { friendlyError } from "@/lib/errors";
import { KIND_LABEL, monthStart, netSales, prevMonth, type DailyRow, type FinanceEntry, type FinanceSummary } from "@/lib/finance";
import { PageBody, PageHeader } from "@/components/date-filter";
import { Notice, inputCls } from "@/components/ui";
import { BalanceCheckForm, EntryForm, ReverseButton } from "./finance-forms";

export const dynamic = "force-dynamic";

function Card({ label, value, hint, tone }: { label: string; value: string; hint?: string; tone?: "bad" | "good" }) {
  return (
    <div className="glass rounded-2xl p-4">
      <div className="text-xs text-stone-500">{label}</div>
      <div className={`tnum mt-1 text-2xl font-bold ${tone === "bad" ? "text-refund" : tone === "good" ? "text-matcha-800" : ""}`}>{value}</div>
      {hint && <div className="mt-0.5 text-xs text-stone-500">{hint}</div>}
    </div>
  );
}

function Rows({ title, rows }: { title: string; rows: [string, string][] }) {
  return (
    <section className="glass overflow-hidden rounded-2xl">
      <div className="px-4 pt-3"><h2 className="font-semibold">{title}</h2></div>
      <table className="w-full p-2 text-sm"><tbody className="divide-y divide-stone-200/70">
        {rows.map(([a, b]) => <tr key={a}><td className="px-4 py-2">{a}</td><td className="tnum px-4 py-2 text-right">{b}</td></tr>)}
      </tbody></table>
    </section>
  );
}

export default async function FinancePage({ searchParams }: { searchParams: Promise<{ month?: string; branch?: string }> }) {
  await requirePermission("finance");
  const sp = await searchParams;
  const today = bangkokToday();
  const monthParam = sp.month && monthStart(sp.month) ? sp.month : today.slice(0, 7);
  const supabase = await createClient();
  const { data: br } = await supabase.from("branches").select("id,name").order("created_at");
  const branches = (br as { id: string; name: string }[] | null) ?? [];
  const branch = branches.some((b) => b.id === sp.branch) ? sp.branch : undefined;
  const [{ data, error }, { data: pv }, { data: dl }] = await Promise.all([
    supabase.rpc("finance_summary", { p_month: `${monthParam}-01`, p_branch: branch ?? null }),
    supabase.rpc("finance_summary", { p_month: `${prevMonth(monthParam)}-01`, p_branch: branch ?? null }),
    supabase.rpc("finance_daily", { p_month: `${monthParam}-01`, p_branch: branch ?? null }),
  ]);
  const s = data as FinanceSummary | null;
  const prev = pv as FinanceSummary | null;
  const daily = ((dl as DailyRow[] | null) ?? []).filter((x) => x.net_sales_satang !== 0 || x.expense_satang !== 0 || x.capital_satang !== 0);
  const { data: ent } = await supabase.from("finance_entries")
    .select("id,branch_id,entry_date,direction,kind,category,amount_satang,note,reverses_id,created_at")
    .gte("entry_date", `${monthParam}-01`).lte("entry_date", s?.to ?? `${monthParam}-31`)
    .order("entry_date", { ascending: false }).order("created_at", { ascending: false }).limit(300);
  const entries = (ent as FinanceEntry[] | null) ?? [];
  const reversed = new Set(entries.filter((e) => e.reverses_id).map((e) => e.reverses_id));
  const b = formatBaht;

  const refunds = s ? s.sales.cash_refunds_satang + s.sales.transfer_refunds_satang : 0;
  const net = s ? s.sales.gross_satang - s.sales.discounts_satang - refunds : 0;
  const profit = s ? net - s.other.expense_total_satang : 0;
  const prevNet = prev ? netSales(prev) : null;
  const prevExp = prev ? prev.other.expense_total_satang : null;
  const prevProfit = prevNet !== null && prevExp !== null ? prevNet - prevExp : null;
  const delta = (cur: number, old: number | null) => old === null || old === 0 ? undefined : `${cur >= old ? "▲" : "▼"} ${Math.abs(Math.round(((cur - old) / Math.abs(old)) * 100))}% จากเดือนก่อน`;
  const pct = s && net > 0 ? Math.round((profit / net) * 100) : null;

  return (
    <PageBody>
      <PageHeader title="การเงินร้าน" subtitle={s ? `${formatDate(s.from)} – ${formatDate(s.to)}` : undefined} />
      <form className="glass flex flex-wrap items-end gap-3 rounded-2xl p-3" action="/finance">
        <label className="text-sm">เดือน<input className={`${inputCls} mt-1`} type="month" name="month" defaultValue={monthParam} max={today.slice(0, 7)} /></label>
        {branches.length > 1 && (
          <label className="text-sm">สาขา
            <select className={`${inputCls} mt-1`} name="branch" defaultValue={branch ?? ""}>
              <option value="">ทุกสาขา</option>
              {branches.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
            </select>
          </label>
        )}
        <button className="min-h-11 rounded-xl bg-matcha-700 px-4 text-white" type="submit">ดู</button>
        <a className="inline-flex min-h-11 items-center rounded-xl border border-stone-300 bg-white/80 px-4" href={`/finance/export?month=${monthParam}${branch ? `&branch=${branch}` : ""}`}>ดาวน์โหลด CSV</a>
      </form>
      {error && <Notice tone="error">{friendlyError(error.message)}</Notice>}
      {s && (
        <>
          {(s.other.unclassified_count > 0 || s.other.pending_count > 0) && (
            <Notice tone="warn">
              {s.other.unclassified_count > 0 && <>มี {s.other.unclassified_count} รายการเงินสดออกที่ไม่ตรงหมวด ({b(s.other.unclassified_satang)}) — ยังไม่นับเป็นค่าใช้จ่าย. </>}
              {s.other.pending_count > 0 && <>มี {s.other.pending_count} รายการรอตรวจสอบ/ปรับยอด ({b(s.other.pending_satang)}).</>}
            </Notice>
          )}
          <div className="grid grid-cols-2 gap-3 md:grid-cols-4">
            <Card label="ยอดขายสุทธิ" value={b(net)} hint={[`${s.sales.order_count} ออเดอร์`, delta(net, prevNet)].filter(Boolean).join(" · ")} />
            <Card label="ค่าใช้จ่าย" value={b(s.other.expense_total_satang)} hint={delta(s.other.expense_total_satang, prevExp)} />
            <Card label="กำไร" value={b(profit)} tone={profit < 0 ? "bad" : "good"} hint={[pct === null ? null : `${pct}%`, delta(profit, prevProfit)].filter(Boolean).join(" · ")} />
            <Card label="เงินลงทุน (ไม่รวมในกำไร)" value={b(s.other.capital_satang)} />
          </div>
          <div className="grid gap-3 md:grid-cols-2">
            <Rows title="ค่าใช้จ่ายแยกหมวด" rows={s.expenses_by_category.length ? s.expenses_by_category.map((e) => [e.category, b(e.amount_satang)]) : [["ไม่มีรายการ", "—"]]} />
            <Rows title="เงินที่ไม่ใช่ยอดขายหรือค่าใช้จ่าย" rows={[
              ["เจ้าของใส่เข้า (สุทธิ)", b(s.other.owner_net_in_satang)],
              ["ฝากเงินสดเข้าบัญชี", b(s.other.deposit_satang)],
              ["รายรับ(จ่าย)อื่น สุทธิ", b(s.other.other_net_in_satang)],
            ]} />
            <Rows title="เงินสด" rows={[
              ["ยอดขายเงินสด", b(s.cash.sales_satang)],
              ["คืนเงินสด", "−" + b(s.cash.refunds_satang)],
              ["เงินสดออก(−)/เข้า(+) อื่น ๆ", (s.cash.movements_net_out_satang > 0 ? "−" : "") + b(Math.abs(s.cash.movements_net_out_satang))],
            ]} />
            {s.bank ? (
              <Rows title="บัญชีธนาคาร" rows={[
                ["ยกมา", b(s.bank.opening_satang)],
                ["ยอดขายโอน", b(s.bank.transfer_sales_satang)],
                ["คืนเงินโอน", "−" + b(s.bank.transfer_refunds_satang)],
                ["รายการอื่น สุทธิ", (s.bank.other_net_out_satang > 0 ? "−" : "") + b(Math.abs(s.bank.other_net_out_satang))],
                ["คงเหลือตามระบบ", b(s.bank.closing_satang)],
              ]} />
            ) : <Notice tone="info">เลือก “ทุกสาขา” เพื่อดูยอดบัญชี</Notice>}
          </div>
        </>
      )}

      {daily.length > 0 && (
        <section className="glass overflow-x-auto rounded-2xl p-2">
          <h2 className="px-2 pt-1 font-semibold">รายวัน</h2>
          <table className="w-full min-w-[520px] text-left text-sm">
            <thead className="text-xs text-stone-500"><tr><th className="px-2 py-1.5">วันที่</th><th className="px-2 text-right">ยอดขายสุทธิ</th><th className="px-2 text-right">ค่าใช้จ่าย</th><th className="px-2 text-right">เงินลงทุน</th><th className="px-2 text-right">ขายหลังหักค่าใช้จ่าย</th></tr></thead>
            <tbody className="divide-y divide-stone-200/70">
              {daily.map((x) => (
                <tr key={x.date}>
                  <td className="px-2 py-2">{formatDate(x.date)}</td>
                  <td className="tnum px-2 text-right">{b(x.net_sales_satang)}</td>
                  <td className="tnum px-2 text-right">{b(x.expense_satang)}</td>
                  <td className="tnum px-2 text-right">{b(x.capital_satang)}</td>
                  <td className={`tnum px-2 text-right ${x.net_sales_satang - x.expense_satang < 0 ? "text-refund" : ""}`}>{b(x.net_sales_satang - x.expense_satang)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      )}

      <h2 className="mt-2 font-semibold">ตรวจยอดบัญชีกับแอปธนาคาร</h2>
      <BalanceCheckForm today={today} />
      {s && s.balance_checks.length > 0 && (
        <div className="glass overflow-x-auto rounded-2xl p-2">
          <table className="w-full min-w-[420px] text-left text-sm">
            <thead className="text-xs text-stone-500"><tr><th className="px-2 py-1.5">วันที่</th><th className="px-2 text-right">จริง</th><th className="px-2 text-right">ระบบ</th><th className="px-2 text-right">ต่าง</th></tr></thead>
            <tbody className="divide-y divide-stone-200/70">
              {s.balance_checks.map((k, i) => {
                const d = k.actual_bank_satang - k.system_bank_satang;
                return <tr key={i}><td className="px-2 py-2">{formatDate(k.check_date)}{k.note && <span className="block text-xs text-stone-500">{k.note}</span>}</td>
                  <td className="tnum px-2 text-right">{b(k.actual_bank_satang)}</td><td className="tnum px-2 text-right">{b(k.system_bank_satang)}</td>
                  <td className={`tnum px-2 text-right ${d === 0 ? "text-matcha-800" : "text-refund"}`}>{d === 0 ? "ตรง" : (d > 0 ? "+" : "−") + b(Math.abs(d))}</td></tr>;
              })}
            </tbody>
          </table>
        </div>
      )}

      <h2 className="mt-2 font-semibold">บันทึกรายการบัญชี</h2>
      <EntryForm today={today} branches={branches} />
      <section className="glass overflow-x-auto rounded-2xl p-2">
        <table className="w-full min-w-[560px] text-left text-sm">
          <thead className="text-xs text-stone-500"><tr><th className="px-2 py-1.5">วันที่</th><th className="px-2">รายการ</th><th className="px-2 text-right">จำนวน</th><th /></tr></thead>
          <tbody className="divide-y divide-stone-200/70">
            {entries.length === 0 ? <tr><td colSpan={4} className="px-2 py-4 text-center text-stone-500">ไม่มีรายการในเดือนนี้</td></tr> : entries.map((e) => (
              <tr key={e.id}>
                <td className="px-2 py-2">{formatDate(e.entry_date)}</td>
                <td className="px-2">{KIND_LABEL[e.kind] ?? e.kind}{e.category ? ` · ${e.category}` : ""}
                  {e.note && <span className="block text-xs text-stone-500">{e.note}</span>}
                  {e.reverses_id && <span className="block text-xs text-unpaid">รายการยกเลิก</span>}
                  {reversed.has(e.id) && <span className="block text-xs text-unpaid">ถูกยกเลิกแล้ว</span>}</td>
                <td className={`tnum px-2 text-right ${e.direction === "out" ? "text-refund" : "text-matcha-800"}`}>{e.direction === "out" ? "−" : "+"}{b(e.amount_satang)}</td>
                <td className="px-2 text-right">{!e.reverses_id && !reversed.has(e.id) && <ReverseButton entryId={e.id} />}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>
    </PageBody>
  );
}
