import { Badge } from "@/components/ui";
import { formatBaht } from "@/lib/money";
import { formatDateTime, formatTime } from "@/lib/time";
import { suspectDuplicates, type ShiftDetail } from "@/lib/shift-detail";

function Stat({ label, value, strong, tone }: { label: string; value: string; strong?: boolean; tone?: "bad" | "good" }) {
  return (
    <div>
      <div className="text-xs text-stone-500">{label}</div>
      <div className={`tnum ${strong ? "text-xl font-bold" : "font-semibold"} ${tone === "bad" ? "text-refund" : tone === "good" ? "text-matcha-800" : ""}`}>{value}</div>
    </div>
  );
}

/** บัญชีของกะเดียว: เปิดกะด้วยเงินเท่าไหร่ รับ/จ่ายอะไรไปบ้าง ควรเหลือเท่าไหร่ (เจ้าของ/ผู้จัดการ) */
export function ShiftLedger({ d, defaultOpen = false }: { d: ShiftDetail; defaultOpen?: boolean }) {
  const s = d.summary;
  const dup = suspectDuplicates(d.movements);
  const reversed = new Set(d.movements.filter((m) => m.reverses_id).map((m) => m.reverses_id as string));
  const closed = d.status === "closed";
  return (
    <section className="glass space-y-3 rounded-2xl p-4">
      <div className="flex flex-wrap items-center gap-2">
        <b className="text-lg">{d.branch_name}</b>
        <span className="text-sm text-stone-600">{d.register_name} · เปิดโดย {d.opened_by_name} · {formatDateTime(d.opened_at)}{closed && d.closed_at ? ` – ${formatTime(d.closed_at)}` : ""}</span>
        <Badge tone={closed ? "neutral" : "paid"}>{closed ? "ปิดกะแล้ว" : "กำลังเปิดอยู่"}</Badge>
      </div>
      {s && s.expected_cash_satang !== undefined && (
        <div className="grid grid-cols-2 gap-3 md:grid-cols-6">
          <Stat label="เปิดกะด้วยเงิน" value={formatBaht(d.opening_cash_satang)} />
          <Stat label="+ ขายเงินสด" value={formatBaht(s.cash_sales_satang ?? 0)} />
          <Stat label="+ เงินสดเข้า" value={formatBaht(s.cash_in_satang ?? 0)} />
          <Stat label="− เงินสดออก" value={formatBaht(s.cash_out_satang ?? 0)} />
          <Stat label="− คืนเงินสด" value={formatBaht(s.cash_refunds_satang ?? 0)} />
          <Stat label="ควรมีในลิ้นชัก" value={formatBaht(s.expected_cash_satang ?? 0)} strong tone="good" />
        </div>
      )}
      {closed && s && s.counted_cash_satang !== undefined && (
        <div className="grid grid-cols-2 gap-3 md:grid-cols-6">
          <Stat label="นับได้จริง" value={formatBaht(s.counted_cash_satang)} />
          <Stat label="ผลต่าง" value={(s.variance_satang ?? 0) === 0 ? "ตรง" : `${(s.variance_satang ?? 0) > 0 ? "เกิน " : "ขาด "}${formatBaht(Math.abs(s.variance_satang ?? 0))}`} tone={(s.variance_satang ?? 0) === 0 ? "good" : "bad"} strong />
        </div>
      )}
      <details open={defaultOpen}>
        <summary className="cursor-pointer text-sm font-medium text-matcha-800">รายการเงินเข้า-ออกในกะนี้ ({d.movements.length})</summary>
        {d.movements.length === 0 ? <p className="py-2 text-sm text-stone-500">ยังไม่มีรายการ</p> : (
          <ul className="mt-1 divide-y divide-stone-200/70 text-sm">
            {d.movements.map((m) => (
              <li key={m.id} className={`flex flex-wrap items-center justify-between gap-2 py-2 ${reversed.has(m.id) ? "text-stone-400 line-through decoration-stone-300" : ""}`}>
                <span className="min-w-0">
                  <span className="tnum text-stone-500">{formatTime(m.created_at)}</span>{" "}
                  <Badge tone={m.direction === "in" ? "paid" : "refund"}>{m.direction === "in" ? "เข้า" : "ออก"}</Badge>{" "}
                  <Badge tone="neutral">{m.channel === "cash" ? "เงินสด" : "โอน"}</Badge>{" "}
                  {m.category}{m.note ? ` — ${m.note}` : ""}
                  <span className="text-xs text-stone-500"> · {d.employee_names[m.employee_id] ?? "-"}</span>
                  {dup.has(m.id) && <> <Badge tone="unpaid">อาจกดซ้ำ</Badge></>}
                  {reversed.has(m.id) && <span className="text-xs"> (กลับรายการแล้ว)</span>}
                </span>
                <span className={`tnum font-semibold ${m.direction === "in" ? "text-paid" : "text-refund"}`}>{m.direction === "in" ? "+" : "−"}{formatBaht(m.amount_satang)}</span>
              </li>
            ))}
          </ul>
        )}
      </details>
    </section>
  );
}
