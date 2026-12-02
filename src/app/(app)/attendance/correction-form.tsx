"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { addAttendanceCorrection } from "@/app/actions/attendance";
import { Button, Field, Notice, inputCls } from "@/components/ui";
import type { Branch } from "@/types/db";

/** เพิ่มรายการเข้า/ออกงานที่ลืมกด (แก้/ลบของเดิมไม่ได้ — เพิ่มได้เฉพาะต่อท้ายและต้องมีเหตุผล) */
export function CorrectionForm({ employees, branches }: { employees: { id: string; name: string; branch_id: string }[]; branches: Branch[] }) {
  const router = useRouter();
  const [employeeId, setEmployeeId] = useState("");
  const [kind, setKind] = useState<"in" | "out">("out");
  const [at, setAt] = useState("");
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<{ tone: "error" | "success"; text: string } | null>(null);

  const submit = async () => {
    setBusy(true); setMsg(null);
    try {
      // ช่องวันที่-เวลาเป็นเวลากรุงเทพ
      const r = await addAttendanceCorrection({ employeeId, kind, at: `${at}:00+07:00`, reason });
      if (!r.ok) return setMsg({ tone: "error", text: r.error });
      setMsg({ tone: "success", text: "บันทึกแล้ว" }); setReason(""); router.refresh();
    } catch { setMsg({ tone: "error", text: "เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณาลองใหม่" }); } finally { setBusy(false); }
  };

  return (
    <div className="glass space-y-3 rounded-2xl p-4">
      <div className="grid gap-3 md:grid-cols-4">
        <Field label="พนักงาน">
          <select className={inputCls} value={employeeId} onChange={(e) => setEmployeeId(e.target.value)}>
            <option value="">— เลือก —</option>
            {employees.map((e) => <option key={e.id} value={e.id}>{e.name}{branches.length > 1 ? ` · ${branches.find((b) => b.id === e.branch_id)?.name ?? ""}` : ""}</option>)}
          </select>
        </Field>
        <Field label="รายการ">
          <select className={inputCls} value={kind} onChange={(e) => setKind(e.target.value as "in" | "out")}>
            <option value="out">ออกงาน</option><option value="in">เข้างาน</option>
          </select>
        </Field>
        <Field label="เวลา"><input className={inputCls} type="datetime-local" value={at} onChange={(e) => setAt(e.target.value)} /></Field>
        <Field label="เหตุผล"><input className={inputCls} maxLength={300} value={reason} onChange={(e) => setReason(e.target.value)} /></Field>
      </div>
      <Button variant="primary" disabled={busy || !employeeId || !at || !reason.trim()} onClick={submit}>เพิ่มรายการ</Button>
      {msg && <Notice tone={msg.tone}>{msg.text}</Notice>}
    </div>
  );
}
