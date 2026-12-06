"use client";
import { useEffect, useRef, useState } from "react";
import Link from "next/link";
import { checkout } from "@/app/actions/pos";
import { Icon } from "@/components/icons";
import { QrCode } from "@/components/qr-code";
import { Button, Modal, NumPad, Notice, cn, inputCls, newKey } from "@/components/ui";
import { bahtToSatang, calcChange, formatBaht, quickCashAmounts } from "@/lib/money";
import { cartTotals, lineTotal, toCheckoutItems, type CartDiscount, type CartLine, type CartTotals } from "@/lib/cart";
import { buildPromptPayPayload } from "@/lib/promptpay";
import { formatOrderNo } from "@/lib/order-status";
import { formatQueueNo, queueUrl } from "@/lib/production";
import { satangToInput } from "@/lib/queries";
import type { Role } from "@/lib/roles";
import type { Customer, MemberSummary, Order } from "@/types/db";
import { MemberPicker } from "./member-picker";
import { MemberResult } from "./member-result";

type Method = "cash" | "transfer";

export function CheckoutDialog({
  open, onClose, shiftId, cart, totals: baseTotals, discount, orders, customers, membershipEnabled, onPaid, role, promptpayId,
}: {
  promptpayId: string | null;
  role: Role;
  open: boolean; onClose: () => void; shiftId: string; cart: CartLine[]; totals: CartTotals;
  discount: CartDiscount | null; orders: Order[]; customers: Customer[] | null; membershipEnabled: boolean; onPaid: () => void;
}) {
  const [method, setMethod] = useState<Method>("cash");
  const [received, setReceived] = useState("");
  const [reference, setReference] = useState("");
  const [confirmedTransfer, setConfirmedTransfer] = useState(false);
  const [customerId, setCustomerId] = useState("");
  const [member, setMember] = useState<MemberSummary | null>(null);
  const [couponId, setCouponId] = useState<string | null>(null);
  const [approvalCode, setApprovalCode] = useState("");
  const [discountNote, setDiscountNote] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [result, setResult] = useState<{ orderId: string; change: number; method: Method; total: number; queue: { queueNo: number; token: string } | null } | null>(null);
  const keyRef = useRef<string>("");
  const lock = useRef(false);

  // เปิดกล่องใหม่ = เริ่มความพยายามชำระใหม่ (key ใหม่) / key เดิมใช้ซ้ำได้เฉพาะตอนลองกดยืนยันซ้ำหลังเน็ตหลุด
  useEffect(() => {
    if (open) {
      keyRef.current = newKey();
      setMethod("cash"); setReceived(""); setReference(""); setConfirmedTransfer(false);
      setCustomerId(""); setMember(null); setCouponId(null); setApprovalCode(""); setDiscountNote(""); setError(null); setResult(null); setSubmitting(false); lock.current = false;
    }
  }, [open]);

  // คูปองส่วนลดของสมาชิกใช้แทนส่วนลดของร้าน (ฐานข้อมูลตรวจซ้ำและปฏิเสธถ้าใช้ซ้อนกัน) — ตัวเลขนี้เป็นการแสดงผล ยอดจริงคำนวณที่เซิร์ฟเวอร์
  const coupon = member?.coupons.find((c) => c.id === couponId && c.discount) ?? null;
  const totals = coupon?.discount
    ? cartTotals(cart, { id: coupon.id, name: coupon.title, kind: coupon.discount.kind, value: coupon.discount.value })
    : baseTotals;
  const activeDiscount = coupon?.discount ? { id: coupon.id, name: coupon.title } : discount;
  const total = totals.total;
  const receivedSatang = method === "cash" ? bahtToSatang(received) : total;
  const change = method === "cash" && receivedSatang !== null ? calcChange(receivedSatang, total) : 0;
  // ส่วนลดที่ตั้งว่า "ต้องอนุมัติ" (ไม่รวมคูปองสมาชิก): แคชเชียร์ต้องมีรหัส 6 หลักจากผู้จัดการ, ผู้จัดการ/เจ้าของต้องระบุเหตุผล
  const needsApproval = !coupon && !!discount?.requiresApproval;
  const isCashier = role === "cashier";
  const approvalOk = !needsApproval || (isCashier ? /^[0-9]{6}$/.test(approvalCode) : discountNote.trim().length > 0);
  const canConfirm =
    !submitting && total > 0 && approvalOk &&
    (method === "cash" ? receivedSatang !== null && receivedSatang >= total : confirmedTransfer);

  const confirm = async () => {
    if (lock.current || !canConfirm || receivedSatang === null) return;   // กันกดซ้ำ
    lock.current = true;
    setSubmitting(true);
    setError(null);
    try {
      const r = await checkout({
        idempotencyKey: keyRef.current, shiftId, items: toCheckoutItems(cart),
        discountId: coupon ? null : discount?.id ?? null, method, receivedSatang,
        reference: method === "transfer" ? reference.trim() || null : null,
        customerId: (membershipEnabled ? member?.member.customer_id : customerId) || null,
        memberCouponId: coupon?.id ?? null,
        approvalCode: needsApproval && isCashier ? approvalCode : null,
        note: needsApproval && !isCashier ? discountNote.trim() : null,
      });
      if (!r.ok) { setError(r.error); lock.current = false; return; }
      setResult({ orderId: r.data!.orderId, change, method, total, queue: r.data!.queue ?? null });
      onPaid();
    } catch {
      // ไม่รู้ว่าเซิร์ฟเวอร์บันทึกแล้วหรือยัง → กดยืนยันอีกครั้งได้ (key เดิม = ไม่ตัดเงินซ้ำ)
      setError("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ — กดยืนยันอีกครั้งได้เลย ระบบจะไม่บันทึกซ้ำ");
      lock.current = false;
    } finally {
      setSubmitting(false);
    }
  };

  // ---------- สำเร็จ ----------
  if (open && result) {
    const paidOrder = orders.find((o) => o.id === result.orderId);
    return (
      <Modal open onClose={onClose} title="ชำระเงินสำเร็จ" dismissable={false}
        footer={
          <div className="flex flex-wrap justify-end gap-2">
            <Link href={`/receipt/${result.orderId}`} target="_blank" className="inline-flex min-h-11 items-center gap-2 rounded-xl border border-stone-300 bg-white/80 px-4">
              <Icon name="printer" size={20} /> ใบเสร็จ
            </Link>
            <Button variant="primary" size="lg" onClick={onClose}>ออเดอร์ใหม่</Button>
          </div>
        }
      >
        <div className="py-4 text-center">
          <div className="mx-auto grid size-16 place-items-center rounded-full bg-green-100 text-paid"><Icon name="check" size={36} /></div>
          <p className="mt-3 text-lg font-semibold">
            {paidOrder ? `ออเดอร์ ${formatOrderNo(paidOrder.order_no)}` : "บันทึกออเดอร์แล้ว"} · {formatBaht(result.total)}
          </p>
          <p className="text-stone-600">{result.method === "cash" ? "รับเงินสด" : "รับเงินโอน"} — ออเดอร์ย้ายไปรายการ “รอทำ” แล้ว</p>
          {result.method === "cash" && (
            <div className="mt-4 rounded-2xl bg-matcha-50 py-4">
              <div className="text-sm text-stone-600">เงินทอน</div>
              <div className="tnum text-5xl font-bold text-matcha-800">{formatBaht(result.change)}</div>
            </div>
          )}
          {result.queue && (
            <div className="mt-4 flex items-center justify-center gap-4 rounded-2xl border border-stone-200 bg-white py-3" data-testid="queue-ticket">
              <div>
                <div className="text-sm text-stone-600">คิวของลูกค้า</div>
                <div className="tnum text-5xl font-extrabold text-matcha-800" data-testid="queue-no">{formatQueueNo(result.queue.queueNo)}</div>
                <div className="mt-1 flex items-center justify-center gap-1 text-xs text-stone-600"><Icon name="qr" size={16} /> สแกนดูสถานะ</div>
              </div>
              <QrCode value={queueUrl(typeof window === "undefined" ? "" : window.location.origin, result.queue.token)} size={132} label="QR ติดตามคิว" />
            </div>
          )}
          <MemberResult orderId={result.orderId} enabled={membershipEnabled} />
        </div>
      </Modal>
    );
  }

  return (
    <Modal
      open={open} onClose={onClose} wide title="ชำระเงิน" dismissable={!submitting}
      footer={
        <div className="flex items-center gap-3">
          <div className="min-w-0 flex-1">
            {error && <Notice tone="error">{error}</Notice>}
          </div>
          <Button onClick={onClose} disabled={submitting}>กลับ</Button>
          <Button variant="primary" size="lg" disabled={!canConfirm} onClick={confirm} className="min-w-56">
            {submitting ? "กำลังบันทึก…" : <>ยืนยันรับชำระ <span className="tnum">{formatBaht(total)}</span></>}
          </Button>
        </div>
      }
    >
      <div className="grid gap-5 md:grid-cols-2">
        {/* สรุปออเดอร์ */}
        <div>
          <h3 className="mb-1 text-sm font-semibold text-stone-500">สรุปออเดอร์</h3>
          <ul className="divide-y divide-stone-200/70 rounded-2xl border border-stone-200 bg-white/80 px-3 text-[15px]">
            {cart.map((l) => (
              <li key={l.key} className="flex justify-between gap-2 py-2">
                <span className="min-w-0">
                  <span className="tnum font-semibold">{l.qty}×</span> {l.name}
                  {l.addons.length > 0 && <span className="block text-xs text-matcha-700">+ {l.addons.map((a) => a.name).join(", ")}</span>}
                </span>
                <span className="tnum">{formatBaht(lineTotal(l))}</span>
              </li>
            ))}
          </ul>
          <dl className="mt-3 space-y-1 text-sm">
            {totals.discount > 0 && (
              <>
                <div className="flex justify-between"><dt>รวมรายการ</dt><dd className="tnum">{formatBaht(totals.subtotal)}</dd></div>
                <div className="flex justify-between text-paid"><dt>ส่วนลด {activeDiscount?.name}</dt><dd className="tnum">−{formatBaht(totals.discount)}</dd></div>
              </>
            )}
            <div className="flex items-baseline justify-between border-t border-stone-300 pt-2">
              <dt className="text-base font-semibold">ยอดที่ต้องชำระ</dt>
              <dd className="tnum text-4xl font-bold text-matcha-800">{formatBaht(total)}</dd>
            </div>
          </dl>
          {needsApproval && (
            <div className="mt-3 space-y-2 rounded-2xl border border-amber-300 bg-amber-50 p-3" data-testid="approval">
              <div className="text-sm font-semibold text-amber-900">ส่วนลดนี้ต้องได้รับอนุมัติ</div>
              {isCashier ? (
                <label className="block text-sm">
                  <span className="mb-1 block text-stone-700">รหัสอนุมัติ 6 หลักจากผู้จัดการ</span>
                  <input className={inputCls} inputMode="numeric" autoComplete="off" maxLength={6} value={approvalCode}
                    onChange={(e) => setApprovalCode(e.target.value.replace(/\D/g, "").slice(0, 6))} placeholder="______" />
                </label>
              ) : (
                <label className="block text-sm">
                  <span className="mb-1 block text-stone-700">เหตุผลที่ให้ส่วนลด (บันทึกไว้ตรวจสอบ)</span>
                  <input className={inputCls} maxLength={300} value={discountNote} onChange={(e) => setDiscountNote(e.target.value)} />
                </label>
              )}
            </div>
          )}
          {membershipEnabled && (
            <MemberPicker
              cart={cart} netSatang={total} grossSatang={baseTotals.subtotal} hasManualDiscount={!!discount}
              summary={member} onSummary={setMember} couponId={couponId} onCoupon={setCouponId} disabled={submitting}
            />
          )}
          {!membershipEnabled && customers && customers.length > 0 && (
            <label className="mt-4 block text-sm">
              <span className="mb-1 block font-medium text-stone-700">ลูกค้า (ไม่บังคับ)</span>
              <select className={inputCls} value={customerId} onChange={(e) => setCustomerId(e.target.value)}>
                <option value="">— ไม่ระบุ —</option>
                {customers.map((c) => <option key={c.id} value={c.id}>{c.name}{c.phone ? ` · ${c.phone}` : ""}</option>)}
              </select>
            </label>
          )}
        </div>

        {/* วิธีชำระ */}
        <div>
          <div className="grid grid-cols-2 gap-2" role="tablist" aria-label="วิธีชำระเงิน">
            {([["cash", "เงินสด", "cash"], ["transfer", "โอนเงิน", "bank"]] as const).map(([m, label, icon]) => (
              <button
                key={m} role="tab" aria-selected={method === m} onClick={() => setMethod(m)} disabled={submitting}
                className={cn(
                  "flex min-h-16 items-center justify-center gap-2 rounded-2xl border text-lg font-semibold",
                  method === m ? "border-matcha-700 bg-matcha-700 text-white" : "border-stone-300 bg-white/80 active:bg-stone-100",
                )}
              >
                <Icon name={icon} size={26} /> {label}
              </button>
            ))}
          </div>

          {method === "cash" ? (
            <div className="mt-3 space-y-3">
              <div className="flex items-baseline justify-between rounded-2xl border border-stone-300 bg-white px-4 py-2">
                <span className="text-sm text-stone-600">รับเงินมา</span>
                <span className="tnum text-3xl font-semibold" data-testid="received">{received === "" ? "฿0" : "฿" + received}</span>
              </div>
              <div className="flex flex-wrap gap-2">
                {quickCashAmounts(total).map((s, i) => (
                  <button key={s} onClick={() => setReceived(satangToInput(s))} className="min-h-11 rounded-full border border-stone-300 bg-white px-4 text-sm font-medium active:bg-matcha-50">
                    {i === 0 ? "พอดี " : ""}{formatBaht(s)}
                  </button>
                ))}
              </div>
              <NumPad value={received} onChange={setReceived} />
              <div className={cn("flex items-baseline justify-between rounded-2xl px-4 py-2", receivedSatang !== null && receivedSatang >= total ? "bg-matcha-50" : "bg-stone-100")}>
                <span className="text-sm text-stone-600">เงินทอน</span>
                <span className="tnum text-3xl font-bold text-matcha-800" data-testid="change">
                  {receivedSatang !== null && receivedSatang >= total ? formatBaht(change) : "—"}
                </span>
              </div>
              {receivedSatang !== null && receivedSatang < total && received !== "" && (
                <p className="text-sm text-refund">รับเงินยังไม่ครบ ขาดอีก {formatBaht(total - receivedSatang)}</p>
              )}
            </div>
          ) : (
            <div className="mt-3 space-y-3">
              <div className="flex items-baseline justify-between rounded-2xl border border-stone-300 bg-white px-4 py-3">
                <span className="text-sm text-stone-600">ยอดที่ต้องได้รับ</span>
                <span className="tnum text-3xl font-semibold">{formatBaht(total)}</span>
              </div>
              {promptpayId && buildPromptPayPayload(promptpayId, total) ? (
                <div className="flex flex-col items-center gap-1 rounded-2xl border border-stone-300 bg-white p-3">
                  <QrCode value={buildPromptPayPayload(promptpayId, total)!} size={240} label={`QR พร้อมเพย์ ${formatBaht(total)}`} />
                  <div className="tnum text-xl font-bold">{formatBaht(total)}</div>
                  <div className="text-xs text-stone-500">ลูกค้าสแกนด้วยแอปธนาคาร — ยอดถูกใส่ไว้ใน QR แล้ว</div>
                </div>
              ) : (
                <Notice tone="warn">ยังไม่ได้ตั้งเลขพร้อมเพย์ (เจ้าของตั้งได้ที่หน้า ตั้งค่า) — ให้ลูกค้าโอนเข้าบัญชีร้านเอง</Notice>
              )}
              <label className="block text-sm">
                <span className="mb-1 block font-medium text-stone-700">เลขอ้างอิง / 4 ตัวท้ายบัญชี (ถ้ามี)</span>
                <input className={inputCls} value={reference} maxLength={100} onChange={(e) => setReference(e.target.value)} placeholder="เช่น เลขที่รายการจากสลิป" />
              </label>
              <label className="flex min-h-14 items-start gap-3 rounded-2xl border border-amber-300 bg-amber-50 p-3">
                <input type="checkbox" className="mt-1 size-6 accent-matcha-700" checked={confirmedTransfer} onChange={(e) => setConfirmedTransfer(e.target.checked)} />
                <span className="text-[15px]">
                  <b>ฉันตรวจสอบแล้วว่าเงินเข้าบัญชีครบ {formatBaht(total)}</b>
                  <span className="block text-xs text-stone-600">ตรวจจากแอปธนาคาร/ข้อความแจ้งเงินเข้า — ไม่ใช่แค่ดูสลิปจากลูกค้า</span>
                </span>
              </label>
            </div>
          )}
        </div>
      </div>
    </Modal>
  );
}
