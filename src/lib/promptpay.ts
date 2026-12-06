/**
 * สร้างข้อความ QR พร้อมเพย์ (EMVCo / Thai QR Payment) แบบระบุจำนวนเงิน — คำนวณในเครื่อง ไม่เรียกบริการภายนอก
 * รองรับเบอร์มือถือ 10 หลัก, เลขบัตรประชาชน/ภาษี 13 หลัก, e-Wallet 15 หลัก
 * ใช้ชนิด 11 (Static ระบุจำนวนเงิน) เหมือน QR จริงของธนาคารที่ใช้ทดสอบ
 * หมายเหตุ: QR นี้ช่วยให้ลูกค้าโอนถูกบัญชี/ถูกยอดเท่านั้น ไม่ได้ยืนยันว่าชำระแล้ว (แคชเชียร์ต้องตรวจเงินเข้าเอง)
 */
export type PromptPayKind = "phone" | "national_id" | "ewallet";

export function promptPayKind(id: string): PromptPayKind | null {
  if (/^0\d{9}$/.test(id)) return "phone";
  if (/^\d{13}$/.test(id)) return "national_id";
  if (/^\d{15}$/.test(id)) return "ewallet";
  return null;
}

/** ตัดช่องว่าง/ขีดออก เช่น "081-234-5678" → "0812345678" */
export function normalizePromptPayId(raw: string): string {
  return raw.replace(/[\s-]/g, "");
}

const tlv = (tag: string, value: string): string => tag + String(value.length).padStart(2, "0") + value;

/** CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF) */
export function crc16(s: string): string {
  let crc = 0xffff;
  for (let i = 0; i < s.length; i++) {
    crc ^= s.charCodeAt(i) << 8;
    for (let b = 0; b < 8; b++) crc = crc & 0x8000 ? ((crc << 1) ^ 0x1021) & 0xffff : (crc << 1) & 0xffff;
  }
  return crc.toString(16).toUpperCase().padStart(4, "0");
}

export function buildPromptPayPayload(id: string, amountSatang: number): string | null {
  const kind = promptPayKind(id);
  if (!kind || !Number.isInteger(amountSatang) || amountSatang <= 0 || amountSatang > 100_000_000_00) return null;
  const target = kind === "phone" ? tlv("01", "0066" + id.slice(1)) : kind === "national_id" ? tlv("02", id) : tlv("03", id);
  const amount = `${Math.floor(amountSatang / 100)}.${String(amountSatang % 100).padStart(2, "0")}`;
  const body =
    tlv("00", "01") + tlv("01", "11") + tlv("29", tlv("00", "A000000677010111") + target) +
    tlv("53", "764") + tlv("58", "TH") + tlv("54", amount);   // ลำดับ tag ตรงกับ QR จริงของธนาคาร
  return body + "6304" + crc16(body + "6304");
}
