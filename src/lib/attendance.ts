/** ลงเวลาเข้า-ออกงาน — ชนิดข้อมูลและตัวช่วยแสดงผล (ตัวเลขจริงคำนวณที่ฐานข้อมูล: my_attendance / attendance_report) */

export const ATTENDANCE_BUCKET = "attendance";
/** รูปถ่ายเก็บกี่วันแล้วลบ (ต้องตรงกับ attendance_photos_due ที่ cron เรียก) */
export const PHOTO_RETENTION_DAYS = 7;
/** รูปที่ยอมรับ: JPEG ไม่เกินขนาดนี้ (หลังถอด base64) */
export const MAX_PHOTO_BYTES = 400 * 1024;

export interface AttendanceSession { in: string; out: string | null; seconds: number | null }
export interface MyAttendance {
  name: string; role: string; can_clock: boolean; status: "in" | "out"; since: string | null;
  sessions: AttendanceSession[]; total_seconds: number;
}

export interface ReportEvent { id: string; kind: "in" | "out"; at: string; correction_reason: string | null; photo_path: string | null; photo_deleted: boolean }
export interface ReportEmployee { employee_id: string; name: string; branch_id: string; total_seconds: number; events: ReportEvent[] }
export interface AttendanceReport { from: string; to: string; employees: ReportEmployee[] }

/** 5400 → "1 ชม. 30 นาที" */
export function formatDuration(seconds: number): string {
  const m = Math.floor(Math.max(0, seconds) / 60);
  const h = Math.floor(m / 60);
  const mm = m % 60;
  if (h === 0) return `${mm} นาที`;
  return mm === 0 ? `${h} ชม.` : `${h} ชม. ${mm} นาที`;
}

/** ตรวจ data URL ของรูป JPEG และคืน bytes (null = ไม่ผ่าน) */
export function decodeJpegDataUrl(dataUrl: string): Uint8Array | null {
  const m = /^data:image\/jpeg;base64,([A-Za-z0-9+/=]+)$/.exec(dataUrl);
  if (!m) return null;
  const buf = Buffer.from(m[1], "base64");
  if (buf.length < 4 || buf.length > MAX_PHOTO_BYTES) return null;
  // JPEG ต้องขึ้นต้นด้วย FF D8 FF
  if (buf[0] !== 0xff || buf[1] !== 0xd8 || buf[2] !== 0xff) return null;
  return new Uint8Array(buf);
}
