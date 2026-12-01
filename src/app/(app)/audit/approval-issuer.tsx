"use client";
import { useState } from "react";
import { createDiscountApproval } from "@/app/actions/branches";
import { Button, Field, Notice, inputCls } from "@/components/ui";
import { formatTime } from "@/lib/time";
import type { Discount } from "@/types/db";

/** ผู้จัดการ/เจ้าของออกรหัส 6 หลัก (ใช้ได้ครั้งเดียว หมดอายุ 10 นาที) ให้แคชเชียร์ใส่ตอนชำระเงิน */
export function ApprovalIssuer({ discounts, branches }: { discounts: Discount[]; branches: { id: string; name: string }[] | null }) {
  const [discountId, setDiscountId] = useState("");
  const [branchId, setBranchId] = useState("");
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [issued, setIssued] = useState<{ code: string; expiresAt: string } | null>(null);

  if (discounts.length === 0) {
    return <Notice tone="info">ยังไม่มีส่วนลดที่ตั้งว่า “ต้องอนุมัติ” — เจ้าของตั้งได้ที่หน้า สินค้า &gt; ส่วนลด</Notice>;
  }
  const valid = !!discountId && reason.trim().length > 0 && (!branches || !!branchId);
  const issue = async () => {
    setBusy(true); setError(null); setIssued(null);
    try {
      const r = await createDiscountApproval({ discountId, reason: reason.trim(), branchId: branches ? branchId : null });
      if (!r.ok) return setError(r.error);
      setIssued(r.data!); setReason("");
    } catch { setError("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณาลองใหม่"); } finally { setBusy(false); }
  };

  return (
    <div className="glass space-y-3 rounded-2xl p-4">
      <div className="grid gap-3 md:grid-cols-3">
        <Field label="ส่วนลด">
          <select className={inputCls} value={discountId} onChange={(e) => setDiscountId(e.target.value)}>
            <option value="">— เลือกส่วนลด —</option>
            {discounts.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}
          </select>
        </Field>
        {branches && (
          <Field label="สาขาที่ใช้">
            <select className={inputCls} value={branchId} onChange={(e) => setBranchId(e.target.value)}>
              <option value="">— เลือกสาขา —</option>
              {branches.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
            </select>
          </Field>
        )}
        <Field label="เหตุผลที่อนุมัติ (บันทึกไว้ตรวจสอบ)"><input className={inputCls} maxLength={300} value={reason} onChange={(e) => setReason(e.target.value)} /></Field>
      </div>
      <Button variant="primary" disabled={busy || !valid} onClick={issue}>ออกรหัสอนุมัติ</Button>
      {error && <Notice tone="error">{error}</Notice>}
      {issued && (
        <div className="rounded-2xl bg-matcha-50 p-4 text-center" data-testid="approval-code">
          <div className="text-sm text-stone-600">บอกรหัสนี้กับแคชเชียร์ (ใช้ได้ครั้งเดียว ถึง {formatTime(issued.expiresAt)})</div>
          <div className="tnum text-5xl font-extrabold tracking-[0.3em] text-matcha-800">{issued.code}</div>
        </div>
      )}
    </div>
  );
}
