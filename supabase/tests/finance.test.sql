-- =====================================================================
-- ทดสอบ 0008: การเงินเจ้าของ  (รันต่อจาก branches/attendance test)
-- =====================================================================
update public.branches set active = true;

-- F1. สิทธิ์
select t.fails('พนักงานเพิ่มรายการไม่ได้', 'cashB', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today(), 'out', 'expense', 'ค่าเช่า', 100000, null, null)$q$, 'FORBIDDEN');
select t.fails('ผู้จัดการเพิ่มรายการไม่ได้', 'mgrB', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today(), 'out', 'expense', 'ค่าเช่า', 100000, null, null)$q$, 'FORBIDDEN');
select t.fails('ผู้จัดการดูสรุปไม่ได้', 'mgrB', $q$select public.finance_summary(public.bkk_today(), null)$q$, 'FORBIDDEN');
select t.fails('ผู้จัดการบันทึกยอดบัญชีไม่ได้', 'mgrB', $q$select public.finance_record_balance_check(public.bkk_today(), 100)$q$, 'FORBIDDEN');
select t.fails('anon เรียกไม่ได้', 'postgres', $q$set local role anon; select public.finance_summary(public.bkk_today(), null)$q$, 'permission denied');
select t.fails('พนักงานเขียนตารางตรงไม่ได้', 'cashB', $q$insert into public.finance_entries(entry_date,direction,kind,category,amount_satang,employee_id,idempotency_key) values (public.bkk_today(),'out','expense','ค่าเช่า',1,auth.uid(),gen_random_uuid())$q$, 'permission denied');

-- F2. ตรวจข้อมูลเข้า
select t.fails('หมวดนอกรายการไม่ได้', 'owner', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today(), 'out', 'expense', 'มั่ว', 100, null, null)$q$, 'INVALID_CATEGORY');
select t.fails('ค่าใช้จ่ายต้องเป็นเงินออก', 'owner', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today(), 'in', 'expense', 'ค่าเช่า', 100, null, null)$q$, 'INVALID_DIRECTION');
select t.fails('จำนวนเงิน 0', 'owner', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today(), 'out', 'expense', 'ค่าเช่า', 0, null, null)$q$, 'INVALID_AMOUNT');
select t.fails('วันที่อนาคต', 'owner', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today() + 1, 'out', 'expense', 'ค่าเช่า', 100, null, null)$q$, 'INVALID_DATE');
select t.fails('เงินลงทุนต้องมีหมายเหตุ', 'owner', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today(), 'out', 'capital', null, 100, null, null)$q$, 'REASON_REQUIRED');
select t.fails('เงินเจ้าของต้องมีหมายเหตุ', 'owner', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today(), 'in', 'owner_in', null, 100, null, null)$q$, 'REASON_REQUIRED');
select t.fails('สาขาไม่มี', 'owner', $q$select public.finance_add_entry(gen_random_uuid(), public.bkk_today(), 'out', 'expense', 'ค่าเช่า', 100, null, gen_random_uuid())$q$, 'BRANCH_NOT_FOUND');

-- F3. ผลต่อสรุป (เทียบก่อน-หลัง)
create temp table f_before(s jsonb);
grant all on f_before to public;
do $$ begin perform t.login('owner'); insert into f_before select public.finance_summary(public.bkk_today(), null); perform t.logout(); end $$;

do $$
declare
  k1 uuid := gen_random_uuid(); k2 uuid := gen_random_uuid(); k3 uuid := gen_random_uuid();
  k4 uuid := gen_random_uuid(); k5 uuid := gen_random_uuid(); k6 uuid := gen_random_uuid();
  id1 uuid; id1b uuid; b jsonb; a jsonb;
begin
  perform t.login('owner');
  b := (select s from f_before);
  id1 := public.finance_add_entry(k1, public.bkk_today(), 'out', 'expense', 'ค่าเช่า', 1500000, 'เช่าเดือนนี้', null);
  perform t.n('idempotent: key เดิมได้ id เดิม', (public.finance_add_entry(k1, public.bkk_today(), 'out', 'expense', 'ค่าเช่า', 1500000, 'เช่าเดือนนี้', null) = id1)::int, 1);
  perform public.finance_add_entry(k2, public.bkk_today(), 'out', 'capital', null, 800000, 'ตู้โชว์', null);
  perform public.finance_add_entry(k3, public.bkk_today(), 'in', 'owner_in', null, 500000, 'เจ้าของใส่เงิน', null);
  perform public.finance_add_entry(k4, public.bkk_today(), 'out', 'pending', null, 12300, 'ไม่รู้ว่าอะไร', null);
  a := public.finance_summary(public.bkk_today(), null);
  perform t.n('ค่าเช่าเข้าหมวด', coalesce((select (e->>'amount_satang')::bigint from jsonb_array_elements(a->'expenses_by_category') e where e->>'category' = 'ค่าเช่า'), 0)
            - coalesce((select (e->>'amount_satang')::bigint from jsonb_array_elements(b->'expenses_by_category') e where e->>'category' = 'ค่าเช่า'), 0), 1500000);
  perform t.n('เงินลงทุนไม่ปนค่าใช้จ่าย: expense_total เพิ่มเท่าค่าเช่า', (a#>>'{other,expense_total_satang}')::bigint - (b#>>'{other,expense_total_satang}')::bigint, 1500000);
  perform t.n('capital เพิ่ม', (a#>>'{other,capital_satang}')::bigint - (b#>>'{other,capital_satang}')::bigint, 800000);
  perform t.n('เงินเจ้าของเพิ่ม', (a#>>'{other,owner_net_in_satang}')::bigint - (b#>>'{other,owner_net_in_satang}')::bigint, 500000);
  perform t.n('รอตรวจสอบนับ', (a#>>'{other,pending_count}')::int - (b#>>'{other,pending_count}')::int, 1);
  perform t.n('ยอดบัญชีเปลี่ยน = -1500000-800000+500000-12300',
              (a#>>'{bank,closing_satang}')::bigint - (b#>>'{bank,closing_satang}')::bigint, -1500000 - 800000 + 500000 - 12300);

  -- ย้อนรายการ
  id1b := public.finance_reverse_entry(k5, id1, 'ลงผิด');
  perform t.n('ย้อนแล้วค่าเช่ากลับเป็นเดิม',
    coalesce((select (e->>'amount_satang')::bigint from jsonb_array_elements(public.finance_summary(public.bkk_today(), null)->'expenses_by_category') e where e->>'category' = 'ค่าเช่า'), 0)
    - coalesce((select (e->>'amount_satang')::bigint from jsonb_array_elements(b->'expenses_by_category') e where e->>'category' = 'ค่าเช่า'), 0), 0);
  perform t.n('ย้อนด้วย key เดิม = id เดิม', (public.finance_reverse_entry(k5, id1, 'ลงผิด') = id1b)::int, 1);
  perform t.logout(); insert into t.ids values ('finRev', id1b), ('finOrig', id1); perform t.login('owner');

  -- ตรวจยอดบัญชี
  a := public.finance_record_balance_check(public.bkk_today(), 123456, 'ตรวจ');
  perform t.n('ส่วนต่าง = จริง - ระบบ', (a->>'difference_satang')::bigint, 123456 - (a->>'system_bank_satang')::bigint);
  perform t.n('บันทึกตรวจเก็บไว้', (select count(*) from public.finance_balance_checks), 1);
  perform t.logout();
end $$;

select t.fails('ย้อนซ้ำไม่ได้', 'owner', format($q$select public.finance_reverse_entry(gen_random_uuid(), %L, 'x')$q$, t.id('finOrig')), 'ALREADY_REVERSED');
select t.fails('ย้อนรายการย้อนไม่ได้', 'owner', format($q$select public.finance_reverse_entry(gen_random_uuid(), %L, 'x')$q$, t.id('finRev')), 'ALREADY_REVERSED');
select t.fails('ย้อนต้องมีเหตุผล', 'owner', format($q$select public.finance_reverse_entry(gen_random_uuid(), %L, ' ')$q$, t.id('finOrig')), 'REASON_REQUIRED');
select t.fails('แก้ไข finance_entries ไม่ได้', 'postgres', $q$update public.finance_entries set amount_satang = 1$q$, 'IMMUTABLE_RECORD');
select t.fails('ลบ finance_entries ไม่ได้', 'postgres', $q$delete from public.finance_entries$q$, 'IMMUTABLE_RECORD');
select t.fails('แก้ balance_checks ไม่ได้', 'postgres', $q$update public.finance_balance_checks set actual_bank_satang = 1$q$, 'IMMUTABLE_RECORD');

-- F4. รายการจากกะ POS จัดหมวดตามชื่อ + กลับรายการหักให้
update public.settings set require_clock_in = false;
do $$
declare b jsonb; a jsonb; v_sh uuid; v_m uuid; v_exp integer;
begin
  perform t.login('owner'); b := public.finance_summary(public.bkk_today(), null); perform t.logout();
  perform t.login('cashB');
  v_sh := public.open_shift(t.id('regB'), 100000);
  perform public.record_cash_movement(gen_random_uuid(), 'out', 'cash', 6000, 'ค่าส่งของ', '60 ส่งของ', null);
  v_m := public.record_cash_movement(gen_random_uuid(), 'out', 'cash', 9000, 'ค่าส่งของ', null, null);
  perform public.record_cash_movement(gen_random_uuid(), 'out', 'cash', 7000, 'มั่วๆ', null, null);
  perform public.record_cash_movement(gen_random_uuid(), 'out', 'cash', 20000, 'ฝากเข้าบัญชี', null, null);
  perform t.logout(); perform t.login('mgrB');
  perform public.reverse_cash_movement(gen_random_uuid(), v_m, 'ผิด');
  perform t.logout(); perform t.login('owner');
  a := public.finance_summary(public.bkk_today(), null);
  perform t.n('POS ค่าส่งของ สุทธิ (หักรายการกลับ)',
    coalesce((select (e->>'amount_satang')::bigint from jsonb_array_elements(a->'expenses_by_category') e where e->>'category' = 'ค่าส่งของ'), 0)
    - coalesce((select (e->>'amount_satang')::bigint from jsonb_array_elements(b->'expenses_by_category') e where e->>'category' = 'ค่าส่งของ'), 0), 6000);
  perform t.n('หมวดไม่รู้จักแยกเป็นรอจัดหมวด', (a#>>'{other,unclassified_satang}')::bigint - (b#>>'{other,unclassified_satang}')::bigint, 7000);
  perform t.n('ฝากเข้าบัญชีไม่นับเป็นค่าใช้จ่าย', (a#>>'{other,deposit_satang}')::bigint - (b#>>'{other,deposit_satang}')::bigint, 20000);
  perform t.n('expense_total เพิ่มเท่าค่าส่งของ', (a#>>'{other,expense_total_satang}')::bigint - (b#>>'{other,expense_total_satang}')::bigint, 6000);
  perform t.logout();
  v_exp := (public.compute_shift_summary(v_sh)->>'expected_cash_satang')::integer;
  perform t.login('cashB'); perform public.close_shift(v_sh, v_exp); perform t.logout();
end $$;

-- F5. กรองรายสาขา: ยอดบัญชีไม่แสดงเมื่อเลือกสาขา
do $$
declare a jsonb; v_b uuid := (select id from public.branches order by created_at limit 1);
begin
  perform t.login('owner');
  a := public.finance_summary(public.bkk_today(), v_b);
  perform t.n('เลือกสาขา: ไม่มียอดบัญชี', (a->'bank' = 'null'::jsonb)::int, 1);
  perform t.logout();
end $$;

-- F6. เจ้าของกลับรายการเมื่อหลายสาขาเปิดกะพร้อมกัน ต้องไม่ถูกถามหากะ และลงกะของสาขาเดียวกับรายการเดิม
do $$
declare shA uuid; shB uuid; m uuid; r uuid; v_branch uuid;
begin
  update public.settings set require_clock_in = false;
  perform t.login('cashier'); shA := public.open_shift(t.id('regA'), 50000); perform t.logout();
  perform t.login('cashB');   shB := public.open_shift(t.id('regB'), 30000);
  m := public.record_cash_movement(gen_random_uuid(), 'out', 'cash', 4000, 'ค่าส่งของ', null, null);
  perform t.logout();
  perform t.login('owner');
  r := public.reverse_cash_movement(gen_random_uuid(), m, 'กดผิด');
  perform t.n('กลับรายการลงกะสาขาเดิม', (select count(*) from public.cash_movements where id = r and shift_id = shB), 1);
  perform t.logout();
  perform t.login('cashier'); perform public.close_shift(shA, (public.compute_shift_summary(shA)->>'expected_cash_satang')::integer); perform t.logout();
  perform t.login('cashB');   perform public.close_shift(shB, (public.compute_shift_summary(shB)->>'expected_cash_satang')::integer); perform t.logout();
end $$;

-- F7. รายงานรายวัน: ผลรวมต้องเท่ากับ finance_summary ของเดือนเดียวกัน
select t.fails('ผู้จัดการดูรายงานรายวันไม่ได้', 'mgrB', $q$select public.finance_daily(public.bkk_today(), null)$q$, 'FORBIDDEN');
do $$
declare s jsonb; d jsonb;
begin
  perform t.login('owner');
  s := public.finance_summary(public.bkk_today(), null);
  d := public.finance_daily(public.bkk_today(), null);
  perform t.n('จำนวนวันในเดือน', jsonb_array_length(d), extract(day from (s->>'to')::date)::int);
  perform t.n('ค่าใช้จ่ายรายวันรวม = สรุปเดือน', (select sum((x->>'expense_satang')::bigint) from jsonb_array_elements(d) x), (s#>>'{other,expense_total_satang}')::bigint);
  perform t.n('เงินลงทุนรายวันรวม = สรุปเดือน', (select sum((x->>'capital_satang')::bigint) from jsonb_array_elements(d) x), (s#>>'{other,capital_satang}')::bigint);
  perform t.n('ยอดขายสุทธิรายวันรวม = สรุปเดือน',
    (select sum((x->>'net_sales_satang')::bigint) from jsonb_array_elements(d) x),
    (s#>>'{sales,gross_satang}')::bigint - (s#>>'{sales,discounts_satang}')::bigint - (s#>>'{sales,cash_refunds_satang}')::bigint - (s#>>'{sales,transfer_refunds_satang}')::bigint);
  perform t.logout();
end $$;

-- F8. sales_daily: ผลรวมต้องเท่ากับ sales_report และสิทธิ์ถูกต้อง
select t.fails('แคชเชียร์ดูยอดขายรายวันไม่ได้', 'cashB', $q$select public.sales_daily(public.bkk_today() - 3, public.bkk_today(), null)$q$, 'FORBIDDEN');
select t.fails('ช่วงวันที่ย้อนกลับ', 'owner', $q$select public.sales_daily(public.bkk_today(), public.bkk_today() - 1, null)$q$, 'INVALID_RANGE');
do $$
declare d jsonb; r jsonb;
begin
  perform t.login('owner');
  d := public.sales_daily(public.bkk_today() - 30, public.bkk_today(), null);
  r := public.sales_report(public.bkk_today() - 30, public.bkk_today(), null);
  perform t.n('มีครบ 31 วัน', jsonb_array_length(d), 31);
  perform t.n('ยอดสุทธิรายวันรวม = sales_report', (select sum((x->>'net_satang')::bigint) from jsonb_array_elements(d) x), (r#>>'{summary,net_satang}')::bigint);
  perform t.n('ออเดอร์รายวันรวม = sales_report', (select sum((x->>'orders')::bigint) from jsonb_array_elements(d) x), (r#>>'{summary,order_count}')::bigint);
  perform t.logout();
  perform t.login('mgrB');
  d := public.sales_daily(public.bkk_today() - 30, public.bkk_today(), null);
  r := public.sales_report(public.bkk_today() - 30, public.bkk_today(), null);
  perform t.n('ผู้จัดการสาขา: ยอดรวม = sales_report ของสาขาตัวเอง', (select sum((x->>'net_satang')::bigint) from jsonb_array_elements(d) x), (r#>>'{summary,net_satang}')::bigint);
  perform t.logout();
end $$;
