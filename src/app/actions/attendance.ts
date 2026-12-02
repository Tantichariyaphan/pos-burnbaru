"use server";
import { randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import { revalidatePath } from "next/cache";
import { z } from "zod";
import { authorize, db, fail, failText, type ActionResult } from "@/lib/actions";
import { ATTENDANCE_BUCKET, decodeJpegDataUrl, type MyAttendance } from "@/lib/attendance";
import { friendlyError } from "@/lib/errors";
import { createAnonClient } from "@/lib/supabase/anon";
import { createAdminClient } from "@/lib/supabase/admin";

const credentials = z.object({ email: z.string().trim().email().max(200), password: z.string().min(1).max(200) });
const BAD_LOGIN = "อีเมลหรือรหัสผ่านไม่ถูกต้อง";

/**
 * ยืนยันตัวตนด้วยอีเมล+รหัสผ่านของพนักงานคนนั้น "แยกจาก session ของเครื่อง POS" (ไม่ตั้ง cookie ไม่ล็อกเอาต์ใคร)
 * แล้วคืนไคลเอนต์ที่ทำงานในนามพนักงานคนนั้น — ฐานข้อมูลยังตรวจสิทธิ์/สาขาด้วย auth.uid() ตามปกติ
 */
async function asEmployee(email: string, password: string) {
  const { data, error } = await createAnonClient().auth.signInWithPassword({ email, password });
  if (error || !data.session) return null;
  const client = createClient(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    global: { headers: { Authorization: `Bearer ${data.session.access_token}` }, fetch: (i, init) => fetch(i, { ...init, cache: "no-store" }) },
  });
  return { client, userId: data.user.id };
}

let bucketReady = false;
async function ensureBucket(admin: ReturnType<typeof createAdminClient>) {
  if (bucketReady) return;
  const { error } = await admin.storage.createBucket(ATTENDANCE_BUCKET, { public: false });
  if (error && !/already exists|duplicate/i.test(error.message)) throw new Error(error.message);
  bucketReady = true;
}

/** หน้าลงเวลา ขั้น 1: ใส่อีเมล+รหัสผ่าน → สถานะวันนี้ + เวลาเข้างานเดือนนี้ */
export async function clockLookup(input: { email: string; password: string }): Promise<ActionResult<MyAttendance>> {
  const p = credentials.safeParse(input);
  if (!p.success) return failText(BAD_LOGIN);
  const who = await asEmployee(p.data.email, p.data.password);
  if (!who) return failText(BAD_LOGIN);
  const { data, error } = await who.client.rpc("my_attendance");
  if (error) return fail(error.message);
  return { ok: true, data: data as MyAttendance };
}

/** ขั้น 2: เลือกเข้า/ออก + รูปถ่าย → บันทึกเวลา (เวลาจากเซิร์ฟเวอร์ฐานข้อมูล) */
export async function clockPunch(input: { email: string; password: string; kind: "in" | "out"; photo: string }): Promise<ActionResult<MyAttendance>> {
  const p = credentials.extend({ kind: z.enum(["in", "out"]), photo: z.string().max(700_000) }).safeParse(input);
  if (!p.success) return failText("ข้อมูลไม่ถูกต้อง");
  const bytes = decodeJpegDataUrl(p.data.photo);
  if (!bytes) return failText("ต้องถ่ายรูปก่อนบันทึกเวลา");
  const who = await asEmployee(p.data.email, p.data.password);
  if (!who) return failText(BAD_LOGIN);

  // เช็กสถานะก่อนอัปโหลดรูป (ไม่ให้ขยะรูปถ้ากดเข้าซ้ำ/ออกซ้ำ) — ฐานข้อมูลตรวจซ้ำอีกชั้นใน clock_punch
  const pre = await who.client.rpc("my_attendance");
  if (pre.error) return fail(pre.error.message);
  const cur = pre.data as MyAttendance;
  if (!cur.can_clock) return failText(friendlyError("FORBIDDEN"));
  if (p.data.kind === "in" && cur.status === "in") return failText(friendlyError("ALREADY_CLOCKED_IN"));
  if (p.data.kind === "out" && cur.status === "out") return failText(friendlyError("NOT_CLOCKED_IN"));

  const admin = createAdminClient();
  const month = new Date().toISOString().slice(0, 7);
  const path = `${who.userId}/${month}/${randomUUID()}.jpg`;
  try {
    await ensureBucket(admin);
    const up = await admin.storage.from(ATTENDANCE_BUCKET).upload(path, bytes, { contentType: "image/jpeg", upsert: false });
    if (up.error) return failText("บันทึกรูปไม่สำเร็จ กรุณาลองใหม่");
  } catch {
    return failText("บันทึกรูปไม่สำเร็จ กรุณาลองใหม่");
  }
  const r = await who.client.rpc("clock_punch", { p_kind: p.data.kind, p_photo_path: path });
  if (r.error) {
    await admin.storage.from(ATTENDANCE_BUCKET).remove([path]);   // ไม่เก็บรูปของรายการที่ไม่ได้บันทึก
    return fail(r.error.message);
  }
  const after = await who.client.rpc("my_attendance");
  return { ok: true, data: after.error ? cur : (after.data as MyAttendance) };
}

/** ผู้จัดการ/เจ้าของเพิ่มรายการแก้ไขเวลา (เช่น ลืมกดออกงาน) — ต้องมีเหตุผล แก้/ลบของเดิมไม่ได้ */
export async function addAttendanceCorrection(input: { employeeId: string; kind: "in" | "out"; at: string; reason: string }): Promise<ActionResult> {
  const a = await authorize("attendance");
  if ("error" in a) return failText(a.error);
  const p = z.object({
    employeeId: z.string().uuid(), kind: z.enum(["in", "out"]),
    at: z.string().datetime({ offset: true }), reason: z.string().trim().min(1, "กรุณาระบุเหตุผล").max(300),
  }).safeParse(input);
  if (!p.success) return failText(p.error.issues[0]?.message ?? "ข้อมูลไม่ถูกต้อง");
  const supabase = await db();
  const { error } = await supabase.rpc("add_attendance_correction", {
    p_employee: p.data.employeeId, p_kind: p.data.kind, p_at: p.data.at, p_reason: p.data.reason,
  });
  if (error) return fail(error.message);
  revalidatePath("/attendance");
  return { ok: true };
}
