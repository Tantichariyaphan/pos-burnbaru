"use server";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { authorize, db, fail, failText, type ActionResult } from "@/lib/actions";

const uuid = z.string().uuid();

export async function addFinanceEntry(input: {
  idempotencyKey: string; entryDate: string; direction: "in" | "out"; kind: string; category?: string;
  amountSatang: number; note?: string; branchId?: string | null;
}): Promise<ActionResult> {
  const a = await authorize("finance");
  if ("error" in a) return failText(a.error);
  const p = z.object({
    idempotencyKey: uuid, entryDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/), direction: z.enum(["in", "out"]),
    kind: z.string().min(1).max(30), category: z.string().trim().max(100).optional(),
    amountSatang: z.number().int().positive().max(1_000_000_000), note: z.string().trim().max(500).optional(),
    branchId: uuid.nullable().optional(),
  }).safeParse(input);
  if (!p.success) return failText("กรุณากรอกวันที่ จำนวนเงิน และรายละเอียดให้ครบ");
  const v = p.data;
  const supabase = await db();
  const { error } = await supabase.rpc("finance_add_entry", {
    p_idempotency_key: v.idempotencyKey, p_entry_date: v.entryDate, p_direction: v.direction, p_kind: v.kind,
    p_category: v.category ?? null, p_amount_satang: v.amountSatang, p_note: v.note ?? null, p_branch: v.branchId ?? null,
  });
  if (error) return fail(error.message);
  revalidatePath("/finance");
  return { ok: true };
}

export async function reverseFinanceEntry(input: { idempotencyKey: string; entryId: string; reason: string }): Promise<ActionResult> {
  const a = await authorize("finance");
  if ("error" in a) return failText(a.error);
  const p = z.object({ idempotencyKey: uuid, entryId: uuid, reason: z.string().trim().min(1).max(500) }).safeParse(input);
  if (!p.success) return failText("กรุณาระบุเหตุผล");
  const supabase = await db();
  const { error } = await supabase.rpc("finance_reverse_entry", {
    p_idempotency_key: p.data.idempotencyKey, p_entry_id: p.data.entryId, p_reason: p.data.reason,
  });
  if (error) return fail(error.message);
  revalidatePath("/finance");
  return { ok: true };
}

export async function recordBalanceCheck(input: { checkDate: string; actualBankSatang: number; note?: string }): Promise<ActionResult<{ systemSatang: number; differenceSatang: number }>> {
  const a = await authorize("finance");
  if ("error" in a) return failText(a.error);
  const p = z.object({
    checkDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/), actualBankSatang: z.number().int().min(-100_000_000_000).max(100_000_000_000),
    note: z.string().trim().max(300).optional(),
  }).safeParse(input);
  if (!p.success) return failText("กรุณากรอกวันที่และยอดเงินในบัญชีให้ถูกต้อง");
  const supabase = await db();
  const { data, error } = await supabase.rpc("finance_record_balance_check", {
    p_check_date: p.data.checkDate, p_actual_bank_satang: p.data.actualBankSatang, p_note: p.data.note ?? null,
  });
  if (error) return fail(error.message);
  const r = data as { system_bank_satang: number; difference_satang: number };
  revalidatePath("/finance");
  return { ok: true, data: { systemSatang: r.system_bank_satang, differenceSatang: r.difference_satang } };
}
