import { requirePermission } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { addDays, bangkokToday, formatDateTime, isIsoDate } from "@/lib/time";
import { ATTENDANCE_BUCKET, formatDuration, type AttendanceReport } from "@/lib/attendance";
import { friendlyError } from "@/lib/errors";
import { DateFilter, PageBody, PageHeader } from "@/components/date-filter";
import { Badge, Notice } from "@/components/ui";
import type { Branch } from "@/types/db";
import { CorrectionForm } from "./correction-form";

export const dynamic = "force-dynamic";

export default async function AttendancePage({ searchParams }: { searchParams: Promise<{ from?: string; to?: string; branch?: string }> }) {
  const me = await requirePermission("attendance");
  const sp = await searchParams;
  const today = bangkokToday();
  const from = isIsoDate(sp.from) ? sp.from : addDays(today, -6);
  const to = isIsoDate(sp.to) && sp.to >= from ? sp.to : today;
  const supabase = await createClient();
  const [br, emps] = await Promise.all([
    supabase.from("branches").select("id,code,name,active").order("created_at"),
    supabase.from("employees").select("id,name,branch_id").neq("role", "owner").eq("active", true).neq("id", me.id).order("name"),
  ]);
  const branches = (br.data as Branch[] | null) ?? [];
  const branch = me.role === "owner" && branches.some((b) => b.id === sp.branch) ? sp.branch : undefined;
  const { data, error } = await supabase.rpc("attendance_report", { p_from: from, p_to: to, p_branch: branch ?? null });
  const report = data as AttendanceReport | null;

  // รูปเปิดผ่านลิงก์ชั่วคราว (10 นาที) — path มาจากฟังก์ชันที่ตรวจสิทธิ์สาขาแล้วเท่านั้น
  const paths = (report?.employees ?? []).flatMap((e) => e.events.map((v) => v.photo_path).filter((x): x is string => !!x));
  const urls = new Map<string, string>();
  if (paths.length > 0) {
    try {
      const signed = await createAdminClient().storage.from(ATTENDANCE_BUCKET).createSignedUrls(paths, 600);
      signed.data?.forEach((s) => { if (s.path && s.signedUrl) urls.set(s.path, s.signedUrl); });
    } catch { /* ไม่มีรูปก็ยังดูเวลาได้ */ }
  }
  const nameOf = (id: string) => branches.find((b) => b.id === id)?.name ?? "-";

  return (
    <PageBody>
      <PageHeader title="เวลาทำงาน" />
      <DateFilter action="/attendance" from={from} to={to} branches={me.role === "owner" ? branches : undefined} branch={branch}
        presets={[{ label: "วันนี้", from: today, to: today }, { label: "7 วัน", from: addDays(today, -6), to: today }, { label: "30 วัน", from: addDays(today, -29), to: today }]} />
      {error && <Notice tone="error">{friendlyError(error.message)}</Notice>}
      {report && report.employees.length === 0 && <Notice tone="info">ไม่มีการลงเวลาในช่วงนี้</Notice>}
      <div className="space-y-3">
        {(report?.employees ?? []).map((e) => (
          <section key={e.employee_id} className="glass rounded-2xl p-4">
            <div className="flex flex-wrap items-baseline justify-between gap-2">
              <h2 className="font-semibold">{e.name} <span className="text-sm font-normal text-stone-500">{nameOf(e.branch_id)}</span></h2>
              <span className="tnum text-sm text-stone-600">รวม {formatDuration(e.total_seconds)}</span>
            </div>
            <ul className="mt-2 divide-y divide-stone-200/70 text-sm">
              {e.events.map((v) => (
                <li key={v.id} className="flex items-center gap-3 py-2">
                  {v.photo_path && urls.get(v.photo_path) ? (
                    // eslint-disable-next-line @next/next/no-img-element
                    <a href={urls.get(v.photo_path)} target="_blank" rel="noreferrer"><img src={urls.get(v.photo_path)} alt="" className="size-14 rounded-lg object-cover" /></a>
                  ) : (
                    <div className="grid size-14 place-items-center rounded-lg bg-stone-100 text-center text-[10px] text-stone-400">{v.photo_deleted ? "รูปถูกลบ" : v.correction_reason ? "แก้ไข" : "-"}</div>
                  )}
                  <div className="min-w-0 flex-1">
                    <div><Badge tone={v.kind === "in" ? "paid" : "neutral"}>{v.kind === "in" ? "เข้างาน" : "ออกงาน"}</Badge> <span className="tnum">{formatDateTime(v.at)}</span></div>
                    {v.correction_reason && <div className="text-xs text-amber-700">แก้ไขโดยผู้จัดการ: {v.correction_reason}</div>}
                  </div>
                </li>
              ))}
            </ul>
          </section>
        ))}
      </div>
      <section className="space-y-2">
        <h2 className="font-semibold">เพิ่มเวลาที่ลืมกด</h2>
        <CorrectionForm employees={(emps.data as { id: string; name: string; branch_id: string }[] | null) ?? []} branches={branches} />
      </section>
    </PageBody>
  );
}
