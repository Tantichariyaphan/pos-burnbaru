/**
 * ตรวจว่าผู้ใช้ LINE เป็นเพื่อนกับ LINE OA ของร้านอยู่ไหม (เรียก GET /v2/bot/profile/{userId} ด้วย channel access token)
 *  - 200  = เป็นเพื่อน (และไม่ได้บล็อก)
 *  - 404  = ยังไม่ได้เพิ่มเพื่อน หรือบล็อกอยู่
 *  - อื่น ๆ (เครือข่ายล่ม/429/5xx/401) = "unknown" — ผู้เรียกควรปล่อยผ่าน ไม่ให้ลูกค้าเข้าไม่ได้เพราะ LINE มีปัญหา
 */
export type Friendship = "friend" | "not_friend" | "unknown";

const friendCache = new Map<string, number>();     // userId → เวลาหมดอายุของผล "เป็นเพื่อน" (กันเรียก LINE ทุกคำขอ)
const TTL_MS = 5 * 60_000;
const MAX_CACHE = 5000;

export async function checkFriendship(userId: string, accessToken: string, fetchImpl: typeof fetch = fetch, now: number = Date.now()): Promise<Friendship> {
  if (!/^U[0-9a-f]{32}$/i.test(userId)) return "unknown";
  const hit = friendCache.get(userId);
  if (hit && hit > now) return "friend";
  try {
    const res = await fetchImpl(`https://api.line.me/v2/bot/profile/${userId}`, {
      headers: { Authorization: `Bearer ${accessToken}` }, cache: "no-store", signal: AbortSignal.timeout(4000),
    });
    if (res.status === 200) {
      if (friendCache.size >= MAX_CACHE) friendCache.clear();
      friendCache.set(userId, now + TTL_MS);
      return "friend";
    }
    if (res.status === 404) { friendCache.delete(userId); return "not_friend"; }
    return "unknown";
  } catch {
    return "unknown";
  }
}

/** ใช้ในชุดทดสอบ */
export function clearFriendCache(): void { friendCache.clear(); }
