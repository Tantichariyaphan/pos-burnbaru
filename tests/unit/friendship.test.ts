import { test } from "node:test";
import assert from "node:assert/strict";
import { checkFriendship, clearFriendCache } from "../../src/lib/line/friendship";

const UID = "U" + "a".repeat(32);
const res = (status: number) => (async () => new Response("{}", { status })) as unknown as typeof fetch;

test("200 = เป็นเพื่อน, 404 = ยังไม่เป็นเพื่อน", async () => {
  clearFriendCache();
  assert.equal(await checkFriendship(UID, "t", res(200)), "friend");
  clearFriendCache();
  assert.equal(await checkFriendship(UID, "t", res(404)), "not_friend");
});

test("LINE ล่ม/429/401/เครือข่ายพัง = unknown (ปล่อยผ่าน)", async () => {
  for (const s of [429, 500, 401]) { clearFriendCache(); assert.equal(await checkFriendship(UID, "t", res(s)), "unknown"); }
  clearFriendCache();
  assert.equal(await checkFriendship(UID, "t", (async () => { throw new Error("net"); }) as unknown as typeof fetch), "unknown");
});

test("ผลเป็นเพื่อนถูกจำไว้ 5 นาที แล้วตรวจใหม่ (เลิกเป็นเพื่อนต้องมีผล)", async () => {
  clearFriendCache();
  let calls = 0;
  const f = (async () => { calls++; return new Response("{}", { status: 200 }); }) as unknown as typeof fetch;
  const t0 = 1_000_000;
  assert.equal(await checkFriendship(UID, "t", f, t0), "friend");
  assert.equal(await checkFriendship(UID, "t", f, t0 + 60_000), "friend");
  assert.equal(calls, 1);
  assert.equal(await checkFriendship(UID, "t", res(404), t0 + 6 * 60_000), "not_friend");
});

test("userId รูปแบบผิด = unknown ไม่เรียก LINE", async () => {
  clearFriendCache();
  let calls = 0;
  const f = (async () => { calls++; return new Response("{}"); }) as unknown as typeof fetch;
  assert.equal(await checkFriendship("../x", "t", f), "unknown");
  assert.equal(calls, 0);
});
