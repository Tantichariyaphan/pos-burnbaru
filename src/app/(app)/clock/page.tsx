import { requirePermission } from "@/lib/auth";
import { PageBody, PageHeader } from "@/components/date-filter";
import { ClockClient } from "./clock-client";

export const dynamic = "force-dynamic";

export default async function ClockPage() {
  await requirePermission("clock");
  return (
    <PageBody>
      <PageHeader title="ลงเวลาเข้า-ออกงาน" />
      <ClockClient />
    </PageBody>
  );
}
