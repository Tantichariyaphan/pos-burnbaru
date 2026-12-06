import { test } from "node:test";
import assert from "node:assert/strict";
import { buildPromptPayPayload, crc16, normalizePromptPayId, promptPayKind } from "../../src/lib/promptpay";

test("CRC16 ตรงกับตัวอย่างจริงของธนาคาร (e-Wallet 50.00 บาท, static)", () => {
  const body = "00020101021129390016A000000677010111031500466603092240953037645802TH540550.006304";
  assert.equal(crc16(body), "C35F");
});

test("สร้างจากเลข e-Wallet เดิม ได้ข้อความตรงกับ QR จริงทั้ง 50 และ 60 บาท", () => {
  assert.equal(buildPromptPayPayload("004666030922409", 5000), "00020101021129390016A000000677010111031500466603092240953037645802TH540550.006304C35F");
  assert.equal(buildPromptPayPayload("004666030922409", 6000), "00020101021129390016A000000677010111031500466603092240953037645802TH540560.006304EE1B");
});

test("เบอร์มือถือ → 0066 + เลขไม่รวม 0 ตัวแรก, มีจำนวนเงิน, CRC ถูกต้อง", () => {
  const p = buildPromptPayPayload("0812345678", 18000)!;
  assert.ok(p.startsWith("00020101021129370016A0000006770101110113006681234567853037645802TH5406180.006304"));
  assert.equal(p.slice(-4), crc16(p.slice(0, -4)));
});

test("จำนวนเงินมีสตางค์ และ 5 บาท", () => {
  assert.match(buildPromptPayPayload("0812345678", 4550)!, /540545\.50/);
  assert.match(buildPromptPayPayload("0812345678", 500)!, /54045\.00/);
  assert.match(buildPromptPayPayload("0812345678", 5)!, /54040\.05/);
});

test("เลขบัตร 13 หลักใช้ tag 02, e-Wallet 15 หลักใช้ tag 03", () => {
  assert.ok(buildPromptPayPayload("1234567890123", 1000)!.includes("0213" + "1234567890123"));
  assert.ok(buildPromptPayPayload("004666030924095", 1000)!.includes("0315" + "004666030924095"));
});

test("ข้อมูลไม่ถูกต้อง → null", () => {
  assert.equal(buildPromptPayPayload("12345", 1000), null);
  assert.equal(buildPromptPayPayload("0812345678", 0), null);
  assert.equal(buildPromptPayPayload("0812345678", 10.5), null);
  assert.equal(promptPayKind("0812345678"), "phone");
  assert.equal(normalizePromptPayId("081-234 5678"), "0812345678");
});
