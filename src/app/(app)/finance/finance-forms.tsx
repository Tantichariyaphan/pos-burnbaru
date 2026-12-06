"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { addFinanceEntry, recordBalanceCheck, reverseFinanceEntry } from "@/app/actions/finance";
import { Button, Field, Notice, cn, inputCls, newKey } from "@/components/ui";
import { ENTRY_KINDS, EXPENSE_CATEGORIES } from "@/lib/finance";
import { bahtToSatang, formatBaht } from "@/lib/money";

type Msg = { tone: "error" | "success"; text: string } | null;

export function EntryForm({ today, branches }: { today: string; branches: { id: string; name: string }[] }) {
  const router = useRouter();
  const [kind, setKind] = useState("expense");
  const def = ENTRY_KINDS.find((k) => k.kind === kind)!;
  const [dir, setDir] = useState<"in" | "out">("out");
  const direction = def.direction === "both" ? dir : def.direction;
  const [date, setDate] = useState(today);
  const [category, setCategory] = useState<string>(EXPENSE_CATEGORIES[0]);
  const [amount, setAmount] = useState("");
  const [note, setNote] = useState("");
  const [branchId, setBranchId] = useState("");
  const [key, setKey] = useState(() => newKey());
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const satang = bahtToSatang(amount);
  const valid = satang !== null && satang > 0 && (!def.needsNote || note.trim().length > 0);

  const submit = async () => {
    if (!valid || satang === null || busy) return;
    setBusy(true); setMsg(null);
    try {
      const r = await addFinanceEntry({
        idempotencyKey: key, entryDate: date, direction, kind, category: kind === "expense" ? category : undefined,
        amountSatang: satang, note: note.trim() || undefined, branchId: branchId || null,
      });
      if (!r.ok) return setMsg({ tone: "error", text: r.error });
      setMsg({ tone: "success", text: `บันทึกแล้ว ${formatBaht(satang)}` });
      setAmount(""); setNote(""); setKey(newKey()); router.refresh();
    } catch { setMsg({ tone: "error", text: "เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กดบันทึกอีกครั้งได้ (ระบบไม่บันทึกซ้ำ)" }); } finally { setBusy(false); }
  };

  return (
    <form className="glass space-y-3 rounded-2xl p-4" onSubmit={(e) => { e.preventDefault(); void submit(); }}>
      <div className="grid gap-3 md:grid-cols-4">
        <Field label="ประเภท">
          <select className={inputCls} value={kind} onChange={(e) => setKind(e.target.value)}>
            {ENTRY_KINDS.map((k) => <option key={k.kind} value={k.kind}>{k.label}</option>)}
          </select>
        </Field>
        {kind === "expense" && (
          <Field label="หมวด">
            <select className={inputCls} value={category} onChange={(e) => setCategory(e.target.value)}>
              {EXPENSE_CATEGORIES.map((c) => <option key={c} value={c}>{c}</option>)}
            </select>
          </Field>
        )}
        {def.direction === "both" && (
          <Field label="ทิศทาง">
            <div className="flex gap-2">
              {(["out", "in"] as const).map((d) => (
                <button type="button" key={d} onClick={() => setDir(d)} className={cn("min-h-11 flex-1 rounded-xl border text-sm", dir === d ? "border-matcha-700 bg-matcha-700 text-white" : "border-stone-300 bg-white/80")}>{d === "out" ? "เงินออก" : "เงินเข้า"}</button>
              ))}
            </div>
          </Field>
        )}
        <Field label="วันที่"><input className={inputCls} type="date" max={today} value={date} onChange={(e) => setDate(e.target.value)} /></Field>
        <Field label="จำนวนเงิน (บาท)"><input className={inputCls} inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="0" /></Field>
        <Field label={def.needsNote ? "รายละเอียด" : "รายละเอียด (ไม่บังคับ)"}><input className={inputCls} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} /></Field>
        {kind === "other_in" && (
          <div className="flex flex-wrap gap-2 md:col-span-4">
            {["ยอดขาย Grab", "ยอดขายออนไลน์/เดลิเวอรี", "ดอกเบี้ย"].map((p) => (
              <button type="button" key={p} onClick={() => setNote(p)} className={cn("min-h-11 rounded-full border px-3 text-sm", note === p ? "border-matcha-700 bg-matcha-50" : "border-stone-300 bg-white/80")}>{p}</button>
            ))}
          </div>
        )}
        {branches.length > 1 && (
          <Field label="สาขา">
            <select className={inputCls} value={branchId} onChange={(e) => setBranchId(e.target.value)}>
              <option value="">ส่วนกลาง</option>
              {branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
            </select>
          </Field>
        )}
      </div>
      {msg && <Notice tone={msg.tone}>{msg.text}</Notice>}
      <Button type="submit" variant="primary" disabled={!valid || busy}>{busy ? "กำลังบันทึก…" : "บันทึกรายการ"}</Button>
    </form>
  );
}

export function ReverseButton({ entryId }: { entryId: string }) {
  const router = useRouter();
  const [open, setOpen] = useState(false);
  const [reason, setReason] = useState("");
  const [key] = useState(() => newKey());
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  if (!open) return <button type="button" className="text-xs text-refund underline" onClick={() => setOpen(true)}>ยกเลิกรายการ</button>;
  return (
    <span className="flex flex-wrap items-center gap-1">
      <input className={cn(inputCls, "!min-h-9 !w-40 !text-sm")} value={reason} maxLength={300} onChange={(e) => setReason(e.target.value)} placeholder="เหตุผล" aria-label="เหตุผล" />
      <Button size="sm" disabled={busy || !reason.trim()} onClick={async () => {
        setBusy(true); setErr(null);
        try { const r = await reverseFinanceEntry({ idempotencyKey: key, entryId, reason }); if (!r.ok) setErr(r.error); else router.refresh(); }
        catch { setErr("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้"); } finally { setBusy(false); }
      }}>ยืนยัน</Button>
      {err && <span className="text-xs text-refund">{err}</span>}
    </span>
  );
}

export function BalanceCheckForm({ today }: { today: string }) {
  const router = useRouter();
  const [date, setDate] = useState(today);
  const [amount, setAmount] = useState("");
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<Msg>(null);
  const satang = bahtToSatang(amount);
  return (
    <div className="glass space-y-3 rounded-2xl p-4">
      <div className="grid gap-3 md:grid-cols-3">
        <Field label="ณ วันที่"><input className={inputCls} type="date" max={today} value={date} onChange={(e) => setDate(e.target.value)} /></Field>
        <Field label="ยอดเงินในบัญชีจริง (บาท)"><input className={inputCls} inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} /></Field>
        <Field label="หมายเหตุ (ไม่บังคับ)"><input className={inputCls} maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} /></Field>
      </div>
      <Button variant="primary" disabled={busy || satang === null} onClick={async () => {
        if (satang === null) return;
        setBusy(true); setMsg(null);
        try {
          const r = await recordBalanceCheck({ checkDate: date, actualBankSatang: satang, note: note.trim() || undefined });
          if (!r.ok) return setMsg({ tone: "error", text: r.error });
          const d = r.data!.differenceSatang;
          setMsg(d === 0 ? { tone: "success", text: "ตรงกับระบบ" } : { tone: "error", text: `ไม่ตรง: ${d > 0 ? "จริงมากกว่าระบบ" : "จริงน้อยกว่าระบบ"} ${formatBaht(Math.abs(d))} (ระบบ ${formatBaht(r.data!.systemSatang)})` });
          setAmount(""); setNote(""); router.refresh();
        } catch { setMsg({ tone: "error", text: "เชื่อมต่อเซิร์ฟเวอร์ไม่ได้" }); } finally { setBusy(false); }
      }}>ตรวจยอด</Button>
      {msg && <Notice tone={msg.tone}>{msg.text}</Notice>}
    </div>
  );
}
