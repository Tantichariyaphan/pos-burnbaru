"use server";
import { after } from "next/server";
import { z } from "zod";
import { authorize, db, fail, failText, type ActionResult } from "@/lib/actions";
import type { ShiftSummary } from "@/lib/shift";
import { flushOutboxSoon } from "@/lib/outbox-flush";

const uuid = z.string().uuid();
const satang = z.number().int().min(0).max(1_000_000_000);

export async function openShift(input: { registerId: string; openingCashSatang: number }): Promise<ActionResult<{ shiftId: string }>> {
  const a = await authorize("pos");
  if ("error" in a) return failText(a.error);
  const p = z.object({ registerId: uuid, openingCashSatang: satang }).safeParse(input);
  if (!p.success) return failText("จำนวนเงินทอนตั้งต้นไม่ถูกต้อง");
  const supabase = await db();
  const { data, error } = await supabase.rpc("open_shift", {
    p_register_id: p.data.registerId, p_opening_cash_satang: p.data.openingCashSatang,
  });
  if (error) return fail(error.message);
  return { ok: true, data: { shiftId: data as string } };
}

export async function getShiftSummary(shiftId: string): Promise<ActionResult<ShiftSummary>> {
  const a = await authorize("pos");
  if ("error" in a) return failText(a.error);
  if (!uuid.safeParse(shiftId).success) return failText("ข้อมูลไม่ถูกต้อง");
  const supabase = await db();
  const { data, error } = await supabase.rpc("get_shift_summary", { p_shift_id: shiftId });
  if (error) return fail(error.message);
  return { ok: true, data: data as ShiftSummary };
}

export interface ShiftMovement { id: string; direction: "in" | "out"; channel: "cash" | "transfer"; amount_satang: number; category: string; reverses_id: string | null }

/** รายการเงินเข้า-ออกที่บันทึกไว้ในกะนี้ — แคชเชียร์ดูได้ (เป็นรายการที่ตัวเองบันทึก) แม้ยอดสรุปเงินสดถูกซ่อนตอนนับเงินแบบปิดตา */
export async function getShiftMovements(shiftId: string): Promise<ActionResult<ShiftMovement[]>> {
  const a = await authorize("pos");
  if ("error" in a) return failText(a.error);
  if (!uuid.safeParse(shiftId).success) return failText("ข้อมูลไม่ถูกต้อง");
  const supabase = await db();
  const { data, error } = await supabase.from("cash_movements")
    .select("id,direction,channel,amount_satang,category,reverses_id").eq("shift_id", shiftId).order("created_at");
  if (error) return fail(error.message);
  return { ok: true, data: (data as ShiftMovement[]) ?? [] };
}

export async function closeShift(input: { shiftId: string; countedCashSatang: number; note?: string }): Promise<ActionResult<ShiftSummary>> {
  const a = await authorize("pos");
  if ("error" in a) return failText(a.error);
  const p = z.object({ shiftId: uuid, countedCashSatang: satang, note: z.string().trim().max(500).optional() }).safeParse(input);
  if (!p.success) return failText("กรุณากรอกเงินสดที่นับได้ให้ถูกต้อง");
  const supabase = await db();
  const { data, error } = await supabase.rpc("close_shift", {
    p_shift_id: p.data.shiftId, p_counted_cash_satang: p.data.countedCashSatang, p_note: p.data.note ?? null,
  });
  if (error) return fail(error.message);
  return { ok: true, data: data as ShiftSummary };
}

const checkoutSchema = z.object({
  idempotencyKey: uuid,
  shiftId: uuid,
  items: z.array(z.object({
    product_id: uuid, quantity: z.number().int().min(1).max(99), addon_ids: z.array(uuid).max(20),
  })).min(1).max(100),
  discountId: uuid.nullable(),
  method: z.enum(["cash", "transfer"]),
  receivedSatang: z.number().int().positive().max(1_000_000_000),
  reference: z.string().trim().max(100).nullable().optional(),
  customerId: uuid.nullable().optional(),
  memberCouponId: uuid.nullable().optional(),
  /** ส่วนลดที่ต้องอนุมัติ: แคชเชียร์ใส่รหัส 6 หลักจากผู้จัดการ; ผู้จัดการ/เจ้าของใส่เหตุผลใน note */
  approvalCode: z.string().trim().regex(/^[0-9]{6}$/).nullable().optional(),
  note: z.string().trim().max(300).nullable().optional(),
});

/** ชำระเงิน: ราคา/ส่วนลด/ยอดรวมคำนวณใหม่ที่ฐานข้อมูล; ส่ง key เดิมซ้ำจะได้ออเดอร์เดิม ไม่ตัดเงินซ้ำ */
export async function checkout(input: z.infer<typeof checkoutSchema>): Promise<ActionResult<{ orderId: string; queue?: { queueNo: number; token: string } | null }>> {
  const a = await authorize("pos");
  if ("error" in a) return failText(a.error);
  const p = checkoutSchema.safeParse(input);
  if (!p.success) return failText("ข้อมูลออเดอร์ไม่ถูกต้อง");
  const v = p.data;
  const supabase = await db();
  // ไม่มีสมาชิก/คูปอง = เส้นทางเดิมของ POS ไม่เปลี่ยน; มีสมาชิกหรือคูปอง = checkout_member_order (ครอบ checkout_order เดิม)
  const useMember = !!(v.memberCouponId || v.customerId);
  const { data, error } = useMember
    ? await supabase.rpc("checkout_member_order", {
        p_idempotency_key: v.idempotencyKey, p_shift_id: v.shiftId, p_items: v.items, p_discount_id: v.discountId,
        p_method: v.method, p_received_satang: v.receivedSatang, p_reference: v.reference ?? null,
        p_customer_id: v.customerId ?? null, p_note: v.note || null, p_member_coupon_id: v.memberCouponId ?? null,
        p_approval_code: v.approvalCode ?? null,
      })
    : await supabase.rpc("checkout_order", {
        p_idempotency_key: v.idempotencyKey, p_shift_id: v.shiftId, p_items: v.items, p_discount_id: v.discountId,
        p_method: v.method, p_received_satang: v.receivedSatang, p_reference: v.reference ?? null,
        p_customer_id: v.customerId ?? null, p_note: v.note || null,
        p_approval_code: v.approvalCode ?? null,
      });
  if (error) return fail(error.message);
  const orderId = data as string;
  // ส่งแจ้งเตือน LINE หลังตอบพนักงานแล้ว — ความล้มเหลวของการแจ้งเตือนไม่กระทบการขาย (cron จะส่งซ้ำ)
  if (useMember) after(flushOutboxSoon);
  // คิวถูกสร้างโดย trigger ตอนบันทึกการชำระเงินอยู่แล้ว — ตรงนี้ "ยืนยัน/ซ่อม" แบบ idempotent และดึงเลขคิว+token สำหรับ QR
  // (ถ้าล้มเหลวหรือยังไม่ได้ apply migration 0004: การขายสำเร็จตามปกติ แค่ไม่มี QR)
  let queue: { queueNo: number; token: string } | null = null;
  try {
    const q = await supabase.rpc("ensure_order_queue", { p_order_id: orderId });
    const row = q.data as { queue_no?: number; public_token?: string } | null;
    if (!q.error && row?.queue_no && row.public_token) queue = { queueNo: row.queue_no, token: row.public_token };
  } catch { /* ไม่กระทบการขาย */ }
  return { ok: true, data: { orderId, queue } };
}

export async function setPrepStatus(input: { orderId: string; status: "preparing" | "done" }): Promise<ActionResult> {
  const a = await authorize("pos");
  if ("error" in a) return failText(a.error);
  const p = z.object({ orderId: uuid, status: z.enum(["preparing", "done"]) }).safeParse(input);
  if (!p.success) return failText("ข้อมูลไม่ถูกต้อง");
  const supabase = await db();
  const { error } = await supabase.rpc("set_order_prep_status", { p_order_id: p.data.orderId, p_status: p.data.status, p_note: null });
  if (error) return fail(error.message);
  return { ok: true };
}
