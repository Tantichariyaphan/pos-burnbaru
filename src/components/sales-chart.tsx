import { formatBaht } from "@/lib/money";

export interface DailySales { date: string; orders: number; gross_satang: number; discounts_satang: number; refunds_satang: number; net_satang: number }

const TH_MONTH = ["ม.ค.", "ก.พ.", "มี.ค.", "เม.ย.", "พ.ค.", "มิ.ย.", "ก.ค.", "ส.ค.", "ก.ย.", "ต.ค.", "พ.ย.", "ธ.ค."];
const TH_DOW = ["อา", "จ", "อ", "พ", "พฤ", "ศ", "ส"];
const short = (iso: string) => { const [, m, d] = iso.split("-").map(Number); return `${d} ${TH_MONTH[m - 1]}`; };
const dow = (iso: string) => { const [y, m, d] = iso.split("-").map(Number); return TH_DOW[new Date(Date.UTC(y, m - 1, d)).getUTCDay()]; };

/** แกนตัวเลขสวย ๆ: 1/2/5 × 10^n */
function niceMax(v: number): number {
  if (v <= 0) return 100;
  const p = 10 ** Math.floor(Math.log10(v));
  for (const m of [1, 2, 2.5, 5, 10]) if (m * p >= v) return m * p;
  return 10 * p;
}

/** กราฟแท่งยอดขายสุทธิรายวัน (SVG ฝั่งเซิร์ฟเวอร์ ไม่พึ่งไลบรารี) */
export function SalesChart({ days }: { days: DailySales[] }) {
  if (days.length === 0) return null;
  const W = 720, H = 240, L = 52, R = 8, T = 12, B = 40;
  const iw = W - L - R, ih = H - T - B;
  const max = niceMax(Math.max(...days.map((d) => d.net_satang)));
  const step = iw / days.length;
  const bw = Math.max(2, Math.min(40, step * 0.7));
  const withSales = days.filter((d) => d.net_satang > 0);
  const total = days.reduce((a, d) => a + d.net_satang, 0);
  const best = withSales.reduce<DailySales | null>((a, d) => (!a || d.net_satang > a.net_satang ? d : a), null);
  const worst = withSales.reduce<DailySales | null>((a, d) => (!a || d.net_satang < a.net_satang ? d : a), null);
  const avg = days.length ? total / days.length : 0;
  const y = (v: number) => T + ih - (Math.max(0, v) / max) * ih;
  const labelEvery = Math.max(1, Math.ceil(days.length / 14));
  const ticks = [0, 0.25, 0.5, 0.75, 1].map((f) => f * max);

  return (
    <section className="glass space-y-3 rounded-2xl p-4">
      <div className="flex flex-wrap items-baseline justify-between gap-2">
        <h2 className="font-semibold">ยอดขายสุทธิรายวัน</h2>
        <span className="text-xs text-stone-500">เฉลี่ย {formatBaht(Math.round(avg))}/วัน (รวมวันที่ไม่มียอด)</span>
      </div>
      <svg viewBox={`0 0 ${W} ${H}`} className="w-full" role="img" aria-label="กราฟแท่งยอดขายสุทธิรายวัน">
        {ticks.map((t) => (
          <g key={t}>
            <line x1={L} x2={W - R} y1={y(t)} y2={y(t)} stroke="#e7e5e4" strokeWidth={1} />
            <text x={L - 6} y={y(t) + 4} textAnchor="end" fontSize={11} fill="#78716c">{t >= 1000_00 ? `${Math.round(t / 100_000 * 10) / 10}k` : Math.round(t / 100)}</text>
          </g>
        ))}
        {days.map((d, i) => {
          const x = L + i * step + (step - bw) / 2;
          const h = Math.max(0, ih - (y(d.net_satang) - T));
          const isBest = best?.date === d.date;
          return (
            <g key={d.date}>
              <rect x={x} y={y(d.net_satang)} width={bw} height={d.net_satang > 0 ? Math.max(h, 1) : 0} rx={Math.min(3, bw / 3)} className={isBest ? "fill-matcha-800" : "fill-matcha-500"}>
                <title>{`${dow(d.date)} ${short(d.date)} — ${formatBaht(d.net_satang)} (${d.orders} ออเดอร์)`}</title>
              </rect>
              {d.net_satang === 0 && <rect x={x} y={T + ih - 2} width={bw} height={2} className="fill-stone-300"><title>{`${dow(d.date)} ${short(d.date)} — ไม่มียอดขาย`}</title></rect>}
              {i % labelEvery === 0 && (
                <text x={x + bw / 2} y={H - B + 14} textAnchor="middle" fontSize={11} fill="#57534e">
                  <tspan x={x + bw / 2}>{short(d.date)}</tspan>
                  <tspan x={x + bw / 2} dy={13} fill="#a8a29e">{dow(d.date)}</tspan>
                </text>
              )}
            </g>
          );
        })}
        <line x1={L} x2={W - R} y1={y(avg)} y2={y(avg)} stroke="#b45309" strokeWidth={1.2} strokeDasharray="5 4" />
        <text x={W - R} y={y(avg) - 4} textAnchor="end" fontSize={11} fill="#b45309">เฉลี่ย</text>
      </svg>
      <p className="text-xs text-stone-500">แกนซ้าย = บาท (k = พัน) · แท่งสีเข้ม = วันที่ขายดีที่สุด · แตะ/วางเมาส์บนแท่งเพื่อดูยอดและจำนวนออเดอร์</p>
      <div className="grid grid-cols-2 gap-3 text-sm md:grid-cols-3">
        <div><div className="text-xs text-stone-500">วันขายดีที่สุด</div><div className="font-semibold">{best ? `${dow(best.date)} ${short(best.date)} · ${formatBaht(best.net_satang)}` : "-"}</div></div>
        <div><div className="text-xs text-stone-500">วันขายน้อยที่สุด (ที่มียอด)</div><div className="font-semibold">{worst ? `${dow(worst.date)} ${short(worst.date)} · ${formatBaht(worst.net_satang)}` : "-"}</div></div>
        <div><div className="text-xs text-stone-500">วันที่ไม่มียอดขาย</div><div className="font-semibold">{days.length - withSales.length} วัน</div></div>
      </div>
    </section>
  );
}
