"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { recordMovement } from "@/app/actions/cash";
import { Button, Field, Notice, cn, inputCls, newKey } from "@/components/ui";
import { EXPENSE_CATEGORIES } from "@/lib/finance";
import { bahtToSatang, formatBaht } from "@/lib/money";

const PRESETS = {
  out: [...EXPENSE_CATEGORIES, "เงินลงทุน", "ฝากเข้าบัญชี", "เงินเจ้าของ"],
  in: ["เพิ่มเงินทอน", "รับเงินอื่น ๆ", "อื่น ๆ"],
};

export interface OpenShiftRef { id: string; branch_id: string }

export interface RecentMovement { shift_id: string | null; direction: "in" | "out"; channel: "cash" | "transfer"; amount_satang: number; category: string; created_at: string }

export function CashForm({ shifts, branches, recent }: { shifts: OpenShiftRef[]; branches: { id: string; name: string }[] | null; recent: RecentMovement[] }) {
  const [branchId, setBranchId] = useState("");
  // เจ้าของเห็นหลายสาขา: ผูกรายการกับกะที่เปิดอยู่ "ของสาขาที่เลือก" เท่านั้น (ห้ามเดาจากกะแรกที่เจอ) / พนักงานสาขา = กะของสาขาตัวเอง
  const shiftId = branches ? shifts.find((s) => s.branch_id === branchId)?.id ?? null : shifts[0]?.id ?? null;
  const router = useRouter();
  const [direction, setDirection] = useState<"in" | "out">("out");
  const [channel, setChannel] = useState<"cash" | "transfer">(shifts.length > 0 ? "cash" : "transfer");
  const [amount, setAmount] = useState("");
  const [category, setCategory] = useState("");
  const [note, setNote] = useState("");
  const [key, setKey] = useState(() => newKey());
  const [busy, setBusy] = useState(false);
  const [dupOk, setDupOk] = useState(false);
  const [msg, setMsg] = useState<{ tone: "error" | "success"; text: string } | null>(null);

  const satang = bahtToSatang(amount);
  const needsShift = channel === "cash" && !shiftId;
  // เจ้าของไม่ผูกสาขา: รายการที่ไม่ผูกกะ (เช่น โอนเงิน) ต้องเลือกสาขา
  const needsBranch = !!branches && !branchId;
  // กันกดซ้ำ: มีรายการเหมือนกันทุกอย่างใน 10 นาทีที่ผ่านมา → ต้องยืนยันก่อนว่าเป็นรายการใหม่จริง
  const duplicate = satang !== null && recent.some((m) => m.direction === direction && m.channel === channel && m.amount_satang === satang
    && m.category === category.trim() && (channel === "transfer" || !shiftId || m.shift_id === shiftId) && Date.now() - new Date(m.created_at).getTime() <= 10 * 60_000);
  const valid = (!duplicate || dupOk) && satang !== null && satang > 0 && category.trim().length > 0 && !needsShift && !needsBranch;

  const seg = (on: boolean) => cn("min-h-12 flex-1 rounded-xl border text-base font-medium", on ? "border-matcha-700 bg-matcha-700 text-white" : "border-stone-300 bg-white/80 active:bg-stone-100");

  const submit = async () => {
    if (!valid || satang === null || busy) return;
    setBusy(true); setMsg(null);
    try {
      const r = await recordMovement({ idempotencyKey: key, direction, channel, amountSatang: satang, category: category.trim(), note: note.trim() || undefined, shiftId, branchId: branches ? branchId || null : null });
      if (!r.ok) return setMsg({ tone: "error", text: r.error });
      setMsg({ tone: "success", text: `บันทึกแล้ว: ${direction === "in" ? "เงินเข้า" : "เงินออก"} ${formatBaht(satang)} (${channel === "cash" ? "เงินสด" : "โอนเงิน"})` });
      setAmount(""); setCategory(""); setNote(""); setKey(newKey()); setDupOk(false);
      router.refresh();
    } catch {
      setMsg({ tone: "error", text: "เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กดบันทึกอีกครั้งได้ (ระบบไม่บันทึกซ้ำ)" });
    } finally {
      setBusy(false);
    }
  };

  return (
    <form className="glass space-y-4 rounded-2xl p-4" onSubmit={(e) => { e.preventDefault(); void submit(); }}>
      <div className="grid gap-4 md:grid-cols-2">
        <div className="space-y-3">
          <div>
            <div className="mb-1 text-sm font-medium text-stone-700">ประเภท</div>
            <div className="flex gap-2">
              <button type="button" className={seg(direction === "out")} onClick={() => { setDirection("out"); setCategory(""); }}>เงินออก</button>
              <button type="button" className={seg(direction === "in")} onClick={() => { setDirection("in"); setCategory(""); }}>เงินเข้า</button>
            </div>
          </div>
          <div>
            <div className="mb-1 text-sm font-medium text-stone-700">ช่องทาง</div>
            <div className="flex gap-2">
              <button type="button" className={seg(channel === "cash")} onClick={() => setChannel("cash")}>เงินสด (ลิ้นชัก)</button>
              <button type="button" className={seg(channel === "transfer")} onClick={() => setChannel("transfer")}>โอนเงิน (บัญชี)</button>
            </div>
            <p className="mt-1 text-xs text-stone-500">
              {channel === "cash" ? "ปรับยอดเงินสดในลิ้นชักของกะนี้" : "ไม่กระทบเงินสดในลิ้นชัก"}
            </p>
          </div>
          <Field label="จำนวนเงิน (บาท)">
            <input className={cn(inputCls, "text-2xl font-semibold")} inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="0" />
          </Field>
        </div>
        <div className="space-y-3">
          <div>
            <div className="mb-1 text-sm font-medium text-stone-700">เหตุผล / หมวด</div>
            <div className="mb-2 flex flex-wrap gap-2">
              {PRESETS[direction].map((p) => (
                <button type="button" key={p} onClick={() => setCategory(p)} className={cn("min-h-11 rounded-full border px-3 text-sm", category === p ? "border-matcha-700 bg-matcha-50" : "border-stone-300 bg-white/80")}>{p}</button>
              ))}
            </div>
            <input className={inputCls} value={category} maxLength={100} onChange={(e) => setCategory(e.target.value)} placeholder="พิมพ์เหตุผลเอง" aria-label="เหตุผล" />
          </div>
          {branches && (
            <Field label="สาขา" hint="เจ้าของไม่ผูกสาขา — เลือกสาขาที่รายการนี้เกิดขึ้น (เงินสดบันทึกลงกะที่เปิดอยู่ของสาขานั้น)">
              <select className={inputCls} value={branchId} onChange={(e) => setBranchId(e.target.value)}>
                <option value="">— เลือกสาขา —</option>
                {branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
              </select>
            </Field>
          )}
          <Field label="หมายเหตุ (ไม่บังคับ)">
            <input className={inputCls} value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} />
          </Field>
        </div>
      </div>
      {duplicate && (
        <Notice tone="warn">
          เพิ่งมีรายการเหมือนกันนี้ภายใน 10 นาที — กันกดซ้ำ
          <label className="mt-2 flex items-center gap-2 text-sm"><input type="checkbox" className="h-5 w-5" checked={dupOk} onChange={(e) => setDupOk(e.target.checked)} />เป็นรายการใหม่จริง (จ่ายอีกครั้ง)</label>
        </Notice>
      )}
      {needsShift && <Notice tone="warn">{branches && !branchId ? "เลือกสาขาก่อน" : "สาขานี้ยังไม่เปิดกะ — รายการเงินสดต้องเปิดกะก่อน (เปิดกะที่หน้า POS)"}</Notice>}
      {msg && <Notice tone={msg.tone}>{msg.text}</Notice>}
      <Button type="submit" variant="primary" size="lg" disabled={!valid || busy} className="w-full md:w-auto">
        {busy ? "กำลังบันทึก…" : "บันทึกรายการ"}
      </Button>
    </form>
  );
}
