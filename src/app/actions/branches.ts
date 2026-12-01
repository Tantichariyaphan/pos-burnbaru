"use server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { authorize, db, fail, failText, type ActionResult } from "@/lib/actions";

const uuid = z.string().uuid();

/** สร้างสาขาใหม่ (เฉพาะเจ้าของ — ฐานข้อมูลตรวจซ้ำ) */
export async function createBranch(input: { code: string; name: string }): Promise<ActionResult> {
  const a = await authorize("branches");
  if ("error" in a) return failText(a.error);
  const p = z.object({
    code: z.string().trim().toUpperCase().regex(/^[A-Z0-9_-]{2,20}$/, "รหัสสาขาใช้ A-Z 0-9 _ - ยาว 2–20 ตัว"),
    name: z.string().trim().min(1, "กรุณากรอกชื่อสาขา").max(100),
  }).safeParse(input);
  if (!p.success) return failText(p.error.issues[0]?.message ?? "ข้อมูลไม่ถูกต้อง");
  const supabase = await db();
  const { error } = await supabase.rpc("create_branch", { p_code: p.data.code, p_name: p.data.name });
  if (error) return fail(error.message);
  revalidatePath("/branches");
  return { ok: true };
}

export async function setBranchActive(input: { branchId: string; active: boolean }): Promise<ActionResult> {
  const a = await authorize("branches");
  if ("error" in a) return failText(a.error);
  const p = z.object({ branchId: uuid, active: z.boolean() }).safeParse(input);
  if (!p.success) return failText("ข้อมูลไม่ถูกต้อง");
  const supabase = await db();
  const { error } = await supabase.rpc("set_branch_active", { p_branch: p.data.branchId, p_active: p.data.active });
  if (error) return fail(error.message);
  revalidatePath("/branches");
  return { ok: true };
}

/** ผู้จัดการ/เจ้าของบันทึกผลตรวจผลต่างเงินสดของกะที่ปิดแล้ว (ต้องมีเหตุผล; ผู้ปิดกะตรวจกะตัวเองไม่ได้ เว้นเจ้าของ) */
export async function reviewShiftVariance(input: { shiftId: string; note: string }): Promise<ActionResult> {
  const a = await authorize("audit");
  if ("error" in a) return failText(a.error);
  const p = z.object({ shiftId: uuid, note: z.string().trim().min(1, "กรุณาระบุเหตุผล/ผลการตรวจสอบ").max(500) }).safeParse(input);
  if (!p.success) return failText(p.error.issues[0]?.message ?? "ข้อมูลไม่ถูกต้อง");
  const supabase = await db();
  const { error } = await supabase.rpc("review_shift_variance", { p_shift_id: p.data.shiftId, p_note: p.data.note });
  if (error) return fail(error.message);
  revalidatePath("/audit");
  return { ok: true };
}

/** ออกรหัสอนุมัติส่วนลด 6 หลัก (ใช้ได้ครั้งเดียว หมดอายุ 10 นาที ผูกกับสาขาและส่วนลดนั้น) */
export async function createDiscountApproval(input: { discountId: string; reason: string; branchId?: string | null }): Promise<ActionResult<{ code: string; expiresAt: string }>> {
  const a = await authorize("discount.approve");
  if ("error" in a) return failText(a.error);
  const p = z.object({
    discountId: uuid, reason: z.string().trim().min(1, "กรุณาระบุเหตุผลการให้ส่วนลด").max(300), branchId: uuid.nullable().optional(),
  }).safeParse(input);
  if (!p.success) return failText(p.error.issues[0]?.message ?? "ข้อมูลไม่ถูกต้อง");
  const supabase = await db();
  const { data, error } = await supabase.rpc("create_discount_approval", {
    p_discount_id: p.data.discountId, p_reason: p.data.reason, p_branch_id: p.data.branchId ?? null,
  });
  if (error) return fail(error.message);
  const r = data as { code: string; expires_at: string };
  return { ok: true, data: { code: r.code, expiresAt: r.expires_at } };
}
