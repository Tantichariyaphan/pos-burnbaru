import { requirePermission } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { addDays, bangkokToday, isIsoDate } from "@/lib/time";
import { friendlyError } from "@/lib/errors";
import { DateFilter, PageBody, PageHeader } from "@/components/date-filter";
import { Notice } from "@/components/ui";
import { BranchesManager, type BranchRow } from "./branches-manager";

export const dynamic = "force-dynamic";

export default async function BranchesPage({ searchParams }: { searchParams: Promise<{ from?: string; to?: string }> }) {
  await requirePermission("branches");
  const sp = await searchParams;
  const today = bangkokToday();
  const from = isIsoDate(sp.from) ? sp.from : today;
  const to = isIsoDate(sp.to) && sp.to >= from ? sp.to : from;
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("branch_overview", { p_from: from, p_to: to });
  return (
    <PageBody>
      <PageHeader title="สาขา" subtitle="ภาพรวมทุกสาขา — ออเดอร์ กะ เงินสด และสต็อกแยกตามสาขา เมนู ราคา และสมาชิกใช้ร่วมกัน" />
      <DateFilter action="/branches" from={from} to={to} presets={[
        { label: "วันนี้", from: today, to: today }, { label: "7 วัน", from: addDays(today, -6), to: today }, { label: "30 วัน", from: addDays(today, -29), to: today },
      ]} />
      {error && <Notice tone="error">{friendlyError(error.message)}</Notice>}
      <BranchesManager rows={(data as BranchRow[] | null) ?? []} />
    </PageBody>
  );
}
