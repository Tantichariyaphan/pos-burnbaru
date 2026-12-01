#!/usr/bin/env bash
# ทดสอบการอัปเกรด 0005 → 0006 กับ "ข้อมูลการเงินที่มีอยู่แล้ว"
#   * ข้อมูลเดิมต้องไม่ถูกแก้แม้แต่แถวเดียว (xmin และเนื้อหาเหมือนเดิม — ไม่มีการเขียนแถวซ้ำ)
#   * ข้อมูลเดิมทั้งหมดต้องอยู่ "สาขาหลัก"
#   * ระบบทำงานต่อได้หลังอัปเกรด (เปิดกะ/ขาย/ปิดกะ)
# ใช้ฐานข้อมูลแยก (<ชื่อ>_mig_test) ไม่แตะฐานที่ใช้รันชุดทดสอบอื่น
set -euo pipefail
cd "$(dirname "$0")/.."
URL="${1:?usage: branches_migration.sh <postgres url ลงท้าย _test>}"
BASE="${URL%/*}"; NAME="${URL##*/}"; NAME="${NAME%%\?*}"
MIG="${NAME%_test}_mig_test"
[[ "$NAME" == *_test ]] || { echo "ปฏิเสธ: ชื่อฐานข้อมูลต้องลงท้าย _test"; exit 2; }

psql "$BASE/postgres" -X -q -c "drop database if exists $MIG" -c "create database $MIG"
trap 'psql "$BASE/postgres" -X -q -c "drop database if exists '"$MIG"'" >/dev/null 2>&1 || true' EXIT
P=(psql "$BASE/$MIG" -X -q -v ON_ERROR_STOP=1)

"${P[@]}" -c "create schema if not exists public" -f tests/00_supabase_stub.sql
for f in migrations/0001_schema.sql migrations/0002_functions.sql migrations/0003_rls.sql migrations/0004_queue_production.sql migrations/0005_membership.sql; do
  "${P[@]}" -f "$f" >/dev/null
done
"${P[@]}" -f seed.sql

# ---- สร้างข้อมูลการเงิน "ก่อนอัปเกรด" ผ่านฟังก์ชันจริง ----
"${P[@]}" <<'SQL'
insert into auth.users(id, email) values ('00000000-0000-4000-8000-0000000000a1', 'owner@mig.test');
insert into auth.users(id, email, raw_app_meta_data) values
  ('00000000-0000-4000-8000-0000000000a2', 'mgr@mig.test', '{"pos_role":"manager","pos_name":"M"}'),
  ('00000000-0000-4000-8000-0000000000a3', 'cash@mig.test', '{"pos_role":"cashier","pos_name":"C"}');
update public.settings set sales_enabled = true, inventory_enabled = true;
insert into public.inventory_items(name, unit, qty_on_hand) values ('วัตถุดิบเดิม', 'g', 1000);

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a3', false);
set role authenticated;
create temp table _ids as
  select (select id from public.products where price_satang is not null and is_active order by name limit 1) as prod,
         public.open_shift((select id from public.registers limit 1), 50000) as shift;
select public.checkout_order(gen_random_uuid(), (select shift from _ids),
       jsonb_build_array(jsonb_build_object('product_id', (select prod from _ids), 'quantity', 2)), null, 'cash', 1000000, null, null, null);
select public.checkout_order(gen_random_uuid(), (select shift from _ids),
       jsonb_build_array(jsonb_build_object('product_id', (select prod from _ids), 'quantity', 1)), null, 'transfer',
       (select price_satang from public.products where id = (select prod from _ids)), 'REF1', null, null);
select public.record_cash_movement(gen_random_uuid(), 'out', 'cash', 1000, 'ซื้อของ', null, (select shift from _ids));
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a2', false);
set role authenticated;
select public.refund_order(gen_random_uuid(), (select id from public.orders order by order_no limit 1), 100, 'cash', 'ทดสอบ', (select shift from _ids));
select public.close_shift((select shift from _ids), 40000);
select public.record_cash_movement(gen_random_uuid(), 'in', 'transfer', 500, 'ดอกเบี้ย');
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a3', false);
set role authenticated;
select public.open_shift((select id from public.registers limit 1), 20000) as second_shift \gset
select public.checkout_order(gen_random_uuid(), :'second_shift'::uuid,
       jsonb_build_array(jsonb_build_object('product_id', (select prod from _ids), 'quantity', 1)), null, 'cash', 1000000, null, null, null);
reset role;
SQL

# ---- ภาพรวมก่อนอัปเกรด: เนื้อหา (ไม่รวมคอลัมน์ branch_id ที่เพิ่มใหม่) + xmin ----
snap_sql() {
  local t
  for t in orders order_items payments refunds cash_movements shifts stock_movements; do
    [[ -n "${first:-}" ]] && echo "union all"
    first=1
    echo "select '$t', count(*), coalesce(md5(string_agg((to_jsonb(t) - 'branch_id')::text || xmin::text, '|' order by id)), '') from public.$t t"
  done
  unset first
}
SNAP="$(snap_sql)"
SNAP_BEFORE="$SNAP"
SNAP_AFTER="$SNAP"

BEFORE=$("${P[@]}" -At -c "$SNAP_BEFORE")
ORDERS_BEFORE=$("${P[@]}" -At -c "select count(*) from public.orders")
[[ "$ORDERS_BEFORE" -ge 3 ]] || { echo "FAIL: ข้อมูลทดสอบไม่ครบ"; exit 1; }

# ---- อัปเกรด ----
"${P[@]}" -f migrations/0006_branches.sql >/dev/null

AFTER=$("${P[@]}" -At -c "$SNAP_AFTER")
if [[ "$BEFORE" != "$AFTER" ]]; then
  echo "FAIL: ข้อมูลการเงินเดิมถูกแก้/เขียนซ้ำ"; diff <(echo "$BEFORE") <(echo "$AFTER") || true; exit 1
fi
echo "ok - ข้อมูลการเงินเดิมไม่ถูกแก้แม้แต่แถวเดียว (เนื้อหา + xmin เหมือนเดิม)"

CHECK=$("${P[@]}" -At -c "
select (select count(*) from public.orders where branch_id <> 'b0000000-0000-4000-8000-000000000001')
     + (select count(*) from public.shifts where branch_id <> 'b0000000-0000-4000-8000-000000000001')
     + (select count(*) from public.refunds where branch_id <> 'b0000000-0000-4000-8000-000000000001')
     + (select count(*) from public.cash_movements where branch_id <> 'b0000000-0000-4000-8000-000000000001')
     + (select count(*) from public.inventory_items where branch_id <> 'b0000000-0000-4000-8000-000000000001')
     + (select count(*) from public.registers where branch_id <> 'b0000000-0000-4000-8000-000000000001')
     + (select count(*) from public.order_counters where branch_id <> 'b0000000-0000-4000-8000-000000000001')
     + (select count(*) from public.employees where role <> 'owner' and branch_id is distinct from 'b0000000-0000-4000-8000-000000000001')")
[[ "$CHECK" == "0" ]] || { echo "FAIL: ข้อมูลเดิมไม่ได้อยู่สาขาหลักทั้งหมด ($CHECK)"; exit 1; }
echo "ok - ข้อมูลเดิมทั้งหมดอยู่สาขาหลัก"

# ---- ระบบทำงานต่อได้: ปิดกะที่เปิดค้างอยู่ แล้วเปิด/ขาย/ปิดต่อ ----
"${P[@]}" <<'SQL'
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a3', false);
set role authenticated;
do $$
declare v_old uuid; v_new uuid; v_o uuid; v_prod uuid; v_no integer; v_last integer;
begin
  select id into v_old from public.shifts where status = 'open';
  select max(order_no) into v_last from public.orders where business_date = public.bkk_today();
  -- ขายต่อบนกะที่เปิดค้างไว้ก่อนอัปเกรด
  select id into v_prod from public.products where price_satang is not null and is_active order by name limit 1;
  v_o := public.checkout_order(gen_random_uuid(), v_old, jsonb_build_array(jsonb_build_object('product_id', v_prod, 'quantity', 1)), null, 'cash', 1000000, null, null, null);
  select order_no into v_no from public.orders where id = v_o;
  if v_no <> v_last + 1 then raise exception 'FAIL: เลขที่ออเดอร์ต้องนับต่อจากเดิม (% → %)', v_last, v_no; end if;
  if (select branch_id from public.orders where id = v_o) <> 'b0000000-0000-4000-8000-000000000001' then
    raise exception 'FAIL: ออเดอร์ใหม่ต้องอยู่สาขาหลัก';
  end if;
  perform public.close_shift(v_old, 1000);
  v_new := public.open_shift((select id from public.registers limit 1), 10000);
  if (select branch_id from public.shifts where id = v_new) <> 'b0000000-0000-4000-8000-000000000001' then
    raise exception 'FAIL: กะใหม่ต้องอยู่สาขาหลัก';
  end if;
  raise notice 'ok - หลังอัปเกรด ขาย/ปิดกะ/เปิดกะต่อได้ เลขที่ออเดอร์ต่อเนื่อง';
end $$;
SQL

echo "✅ migration 0006 กับข้อมูลเดิม: ผ่าน"
