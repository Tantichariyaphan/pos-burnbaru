"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { saveSettings } from "@/app/actions/settings";
import { Button, Field, Notice, inputCls } from "@/components/ui";
import { bahtToSatang } from "@/lib/money";
import type { Settings } from "@/types/db";

export function SettingsForm({ settings, missingPrices }: { settings: Settings; missingPrices: string[] }) {
  const router = useRouter();
  const [s, setS] = useState(settings);
  const [tol, setTol] = useState(String((settings.variance_tolerance_satang ?? 0) / 100));
  const [limit, setLimit] = useState(settings.manager_refund_limit_satang ? String(settings.manager_refund_limit_satang / 100) : "");
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<{ tone: "error" | "success"; text: string } | null>(null);

  const save = async () => {
    const tolSatang = bahtToSatang(tol === "" ? "0" : tol);
    const limitSatang = limit.trim() === "" ? null : bahtToSatang(limit);
    if (tolSatang === null || (limit.trim() !== "" && (limitSatang === null || limitSatang <= 0))) return setMsg({ tone: "error", text: "จำนวนเงินในหมวดความรัดกุมไม่ถูกต้อง" });
    setBusy(true); setMsg(null);
    try {
      const r = await saveSettings({ shopName: s.shop_name, receiptFooter: s.receipt_footer, salesEnabled: s.sales_enabled, inventoryEnabled: s.inventory_enabled, customersEnabled: s.customers_enabled, varianceToleranceSatang: tolSatang, managerRefundLimitSatang: limitSatang, requireClockIn: s.require_clock_in ?? false, promptpayId: s.promptpay_id ?? null });
      if (!r.ok) return setMsg({ tone: "error", text: r.error });
      setMsg({ tone: "success", text: "บันทึกแล้ว" }); router.refresh();
    } catch { setMsg({ tone: "error", text: "เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณาลองใหม่" }); } finally { setBusy(false); }
  };
  const Toggle = ({ k, label, hint }: { k: "sales_enabled" | "inventory_enabled" | "customers_enabled"; label: string; hint: string }) => (
    <label className="flex min-h-14 items-start gap-3 rounded-2xl border border-stone-200 bg-white/70 p-3">
      <input type="checkbox" className="mt-0.5 size-6 accent-matcha-700" checked={s[k]} onChange={(e) => setS({ ...s, [k]: e.target.checked })} />
      <span><b>{label}</b><span className="block text-sm text-stone-600">{hint}</span></span>
    </label>
  );

  return (
    <div className="glass max-w-2xl space-y-4 rounded-2xl p-4">
      <Field label="ชื่อร้าน (แสดงบนใบเสร็จ)"><input className={inputCls} value={s.shop_name} onChange={(e) => setS({ ...s, shop_name: e.target.value })} /></Field>
      <Field label="ข้อความท้ายใบเสร็จ"><input className={inputCls} value={s.receipt_footer} onChange={(e) => setS({ ...s, receipt_footer: e.target.value })} /></Field>
      {missingPrices.length > 0 && (
        <Notice tone="warn">
          ยังมีเมนูที่เปิดใช้งานแต่ไม่มีราคา: {missingPrices.join(", ")} — <Link href="/products" className="underline">ไปตั้งราคา</Link> หรือปิดการใช้งานก่อน จึงจะเปิดขายได้
        </Notice>
      )}
      <Field label="เลขพร้อมเพย์รับโอน" hint="เบอร์มือถือ / เลขบัตรประชาชน / e-Wallet — ใช้สร้าง QR พร้อมยอดเงินในหน้าชำระเงิน (เว้นว่าง = ไม่แสดง QR)">
        <input className={inputCls} inputMode="numeric" value={s.promptpay_id ?? ""} maxLength={20} placeholder="เช่น 0812345678" onChange={(e) => setS({ ...s, promptpay_id: e.target.value })} />
      </Field>
      <Toggle k="sales_enabled" label="เปิดรับชำระเงิน (เปิดการขาย)" hint="ยืนยันราคาเมนูทั้งหมดถูกต้องแล้วจึงเปิด — ปิดไว้ = หน้า POS คิดเงินไม่ได้" />
      <Toggle k="inventory_enabled" label="ตัดสต็อกอัตโนมัติตามสูตร" hint="ตัดวัตถุดิบตอนชำระเงิน ตามสูตรที่ผูกไว้ในหน้า “สต็อก”" />
      <label className="flex min-h-14 items-start gap-3 rounded-2xl border border-stone-200 bg-white/70 p-3">
        <input type="checkbox" className="mt-0.5 size-6 accent-matcha-700" checked={s.require_clock_in ?? false} onChange={(e) => setS({ ...s, require_clock_in: e.target.checked })} />
        <span><b>ต้องลงเวลาเข้างานก่อนเปิดกะ</b><span className="block text-sm text-stone-600">เจ้าของไม่ต้องลงเวลา</span></span>
      </label>
      <Toggle k="customers_enabled" label="เลือกลูกค้าในหน้าชำระเงิน" hint="แสดงช่องเลือกลูกค้า (ไม่บังคับ)" />
      <div className="space-y-3 rounded-2xl border border-stone-200 bg-white/70 p-3">
        <div className="font-semibold">ความรัดกุมทางการเงิน</div>
        <Field label="เกณฑ์ผลต่างเงินสดตอนปิดกะ (บาท)" hint="ผลต่างที่เกินค่านี้จะเข้าคิว “รอตรวจสอบ” ให้ผู้จัดการ/เจ้าของ — 0 = ทุกครั้งที่เงินไม่ตรง">
          <input className={inputCls} inputMode="decimal" value={tol} onChange={(e) => setTol(e.target.value)} />
        </Field>
        <Field label="วงเงินคืนเงินของผู้จัดการต่อรายการ (บาท)" hint="เกินวงเงินนี้ต้องให้เจ้าของร้านทำรายการ — เว้นว่าง = ไม่จำกัด">
          <input className={inputCls} inputMode="decimal" value={limit} placeholder="ไม่จำกัด" onChange={(e) => setLimit(e.target.value)} />
        </Field>
      </div>
      {msg && <Notice tone={msg.tone}>{msg.text}</Notice>}
      <Button variant="primary" size="lg" disabled={busy || !s.shop_name.trim()} onClick={save}>บันทึกการตั้งค่า</Button>
    </div>
  );
}
