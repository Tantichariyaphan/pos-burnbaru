import "server-only";
import { ATTENDANCE_BUCKET, PHOTO_RETENTION_DAYS } from "@/lib/attendance";
import { createAdminClient } from "@/lib/supabase/admin";

/** ลบรูปลงเวลาที่เก่ากว่า PHOTO_RETENTION_DAYS วัน (Storage + ทำเครื่องหมายในฐานข้อมูล) — เรียกจาก cron; ประวัติเวลาไม่ถูกลบ */
export async function purgeOldAttendancePhotos(): Promise<{ removed: number }> {
  const db = createAdminClient();
  const due = await db.rpc("attendance_photos_due", { p_days: PHOTO_RETENTION_DAYS });
  if (due.error) throw new Error(due.error.message);
  const rows = (due.data as { event_id: string; path: string }[] | null) ?? [];
  if (rows.length === 0) return { removed: 0 };
  const rm = await db.storage.from(ATTENDANCE_BUCKET).remove(rows.map((r) => r.path));
  if (rm.error) throw new Error(rm.error.message);
  const mark = await db.rpc("attendance_photos_mark_deleted", { p_ids: rows.map((r) => r.event_id) });
  if (mark.error) throw new Error(mark.error.message);
  return { removed: rows.length };
}
