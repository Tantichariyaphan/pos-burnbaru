"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { reviewShiftVariance } from "@/app/actions/branches";
import { Badge, Button, Notice, inputCls } from "@/components/ui";
import { formatBaht } from "@/lib/money";
import { formatDateTime } from "@/lib/time";

export interface PendingReview { shift_id: string; branch_id: string; variance_satang: number; created_at: string; closed_by: string | null; closed_by_id?: string | null }

export function ReviewList({ items, isOwner }: { items: (PendingReview & { branch_name: string })[]; meId: string; isOwner: boolean }) {
  const router = useRouter();
  const [notes, setNotes] = useState<Record<string, string>>({});
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const submit = async (id: string) => {
    setBusy(id); setError(null);
    try {
      const r = await reviewShiftVariance({ shiftId: id, note: notes[id] ?? "" });
      if (!r.ok) return setError(r.error);
      router.refresh();
    } catch { setError("เชื่อมต่อเซิร์ฟเวอร์ไม่ได้ กรุณาลองใหม่"); } finally { setBusy(null); }
  };

  if (items.length === 0) return <Notice tone="success">ไม่มีกะที่รอตรวจสอบ</Notice>;
  return (
    <div className="space-y-2">
      {error && <Notice tone="error">{error}</Notice>}
      <ul className="glass divide-y divide-stone-200/70 rounded-2xl px-3">
        {items.map((x) => (
          <li key={x.shift_id} className="space-y-2 py-3">
            <div className="flex flex-wrap items-center gap-2">
              <b>{x.branch_name}</b>
              <span className="text-sm text-stone-600">ปิดกะโดย {x.closed_by ?? "-"} · {formatDateTime(x.created_at)}</span>
              <Badge tone="unpaid">{x.variance_satang > 0 ? "เงินเกิน " : "เงินขาด "}{formatBaht(Math.abs(x.variance_satang))}</Badge>
            </div>
            <div className="flex flex-wrap gap-2">
              <input className={inputCls + " min-w-0 flex-1"} placeholder="ผลการตรวจสอบ/เหตุผล (จำเป็น) เช่น นับซ้ำแล้ว ทอนผิด 20 บาท" maxLength={500}
                value={notes[x.shift_id] ?? ""} onChange={(e) => setNotes({ ...notes, [x.shift_id]: e.target.value })} />
              <Button variant="primary" disabled={busy === x.shift_id || !(notes[x.shift_id] ?? "").trim()} onClick={() => submit(x.shift_id)}>บันทึกว่าตรวจแล้ว</Button>
            </div>
          </li>
        ))}
      </ul>
      {!isOwner && <p className="text-xs text-stone-500">ผู้ปิดกะตรวจสอบกะของตัวเองไม่ได้ — ต้องให้ผู้จัดการคนอื่นหรือเจ้าของตรวจ</p>}
    </div>
  );
}
