import { test } from "node:test";
import assert from "node:assert/strict";
import { buildPromptPayPayload, crc16, normalizePromptPayId, promptPayKind } from "../../src/lib/promptpay";

test("CRC16 ตรงกับตัวอย่างจริงของธนาคาร (e-Wallet 50.00 บาท, static)", () => {
  const body = "00020101021129390016A000000677010111031500466603092240953037645802TH540550.006304";
  assert.equal(crc16(body), "C35F");
});

test("เบอร์มือถือ → 0066 + เลขไม่รวม 0 ตัวแรก, มีจำนวนเงิน, CRC ถูกต้อง", () => {
  const p = buildPromptPayPayload("0812345678", 18000)!;
  assert.ok(p.startsWith("00020101021229370016A000000677010111011300668123456785303764540" + "6180.00" + "5802TH6304"));
  assert.equal(p.slice(-4), crc16(p.slice(0, -4)));
});

test("จำนวนเงินมีสตางค์ และ 5 บาท", () => {
  assert.match(buildPromptPayPayload("0812345678", 4550)!, /5405 ?45\.50|540545\.50/);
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
