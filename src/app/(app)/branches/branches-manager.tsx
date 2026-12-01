"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { createBranch, setBranchActive } from "@/app/actions/branches";
import { Icon } from "@/components/icons";
import { Badge, Button, Field, Modal, Notice, inputCls } from "@/components/ui";
import { formatBaht } from "@/lib/money";
import type { ActionResult } from "@/lib/actions";

export interface BranchRow {
  branch_id: string; code: string; name: string; active: boolean; order_count: number; gross_satang: number; discounts_satang: number;
  refunds_satang: number; cash_out_satang: number; variance_satang: number; open_shifts: number; pending_reviews: number;
}

export function BranchesManager({ rows }: { rows: BranchRow[] }) {
  const router = useRouter();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [form, setForm] = useState<{ code: string; name: string } | null>(null);
  const run = async (fn: () => Promise<ActionResult>, ok?: () => void) => {
    setBusy(true); setError(null);
    try { const r = await fn(); if (!r.ok) return setError(r.error); ok?.(); router.refresh(); }
    catch { setError("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณาลองใหม่"); } finally { setBusy(false); }
  };

  return (
    <div className="space-y-4">
      <Button variant="primary" onClick={() => { setForm({ code: "", name: "" }); setError(null); }}><Icon name="plus" size={18} /> เพิ่มสาขา</Button>
      {error && !form && <Notice tone="error">{error}</Notice>}
      <div className="grid gap-3 md:grid-cols-2">
        {rows.map((b) => (
          <section key={b.branch_id} className="glass space-y-2 rounded-2xl p-4">
            <div className="flex items-center gap-2">
              <h2 className="text-lg font-semibold">{b.name}</h2>
              <Badge tone="neutral">{b.code}</Badge>
              {!b.active && <Badge tone="unpaid">ปิดใช้งาน</Badge>}
              <div className="ml-auto">
                <Button size="sm" disabled={busy} onClick={() => run(() => setBranchActive({ branchId: b.branch_id, active: !b.active }))}>{b.active ? "ปิดสาขา" : "เปิดสาขา"}</Button>
              </div>
            </div>
            <dl className="grid grid-cols-2 gap-x-4 gap-y-1 text-sm">
              <dt className="text-stone-600">ออเดอร์</dt><dd className="tnum text-right">{b.order_count}</dd>
              <dt className="text-stone-600">ยอดขาย (ก่อนลด)</dt><dd className="tnum text-right">{formatBaht(b.gross_satang)}</dd>
              <dt className="text-stone-600">ส่วนลด</dt><dd className="tnum text-right">−{formatBaht(b.discounts_satang)}</dd>
              <dt className="text-stone-600">คืนเงิน</dt><dd className="tnum text-right">−{formatBaht(b.refunds_satang)}</dd>
              <dt className="text-stone-600">เงินสดออก</dt><dd className="tnum text-right">{formatBaht(b.cash_out_satang)}</dd>
              <dt className="text-stone-600">ผลต่างเงินสดรวม (ปิดกะแล้ว)</dt>
              <dd className={`tnum text-right ${b.variance_satang === 0 ? "" : "font-semibold text-refund"}`}>{(b.variance_satang > 0 ? "+" : "") + formatBaht(b.variance_satang)}</dd>
              <dt className="text-stone-600">กะที่เปิดอยู่</dt><dd className="tnum text-right">{b.open_shifts}</dd>
              <dt className="text-stone-600">รอตรวจสอบ</dt>
              <dd className="tnum text-right">{b.pending_reviews > 0 ? <Badge tone="unpaid">{b.pending_reviews} กะ</Badge> : 0}</dd>
            </dl>
          </section>
        ))}
      </div>
      {rows.length === 0 && <Notice tone="warn">ยังไม่มีข้อมูลสาขา (ตรวจว่า apply migration 0006 แล้ว)</Notice>}

      <Modal open={!!form} onClose={() => setForm(null)} title="เพิ่มสาขา"
        footer={<div className="flex items-center justify-end gap-2">
          {error && <div className="mr-auto flex-1"><Notice tone="error">{error}</Notice></div>}
          <Button onClick={() => setForm(null)}>ยกเลิก</Button>
          <Button variant="primary" disabled={busy || !form?.code.trim() || !form?.name.trim()} onClick={() => form && run(() => createBranch(form), () => setForm(null))}>สร้างสาขา</Button>
        </div>}>
        {form && (
          <div className="space-y-3">
            <Field label="รหัสสาขา" hint="A-Z 0-9 _ - ยาว 2–20 ตัว แก้ไขภายหลังไม่ได้ เช่น BKK2">
              <input className={inputCls} value={form.code} maxLength={20} onChange={(e) => setForm({ ...form, code: e.target.value.toUpperCase() })} />
            </Field>
            <Field label="ชื่อสาขา"><input className={inputCls} value={form.name} maxLength={100} onChange={(e) => setForm({ ...form, name: e.target.value })} /></Field>
            <Notice tone="info">ระบบสร้างเครื่อง POS เครื่องแรกให้อัตโนมัติ — จากนั้นสร้างพนักงานผูกสาขานี้ที่หน้า “พนักงาน”</Notice>
          </div>
        )}
      </Modal>
    </div>
  );
}
