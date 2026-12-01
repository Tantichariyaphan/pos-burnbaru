-- =====================================================================
-- ทดสอบ 0006: หลายสาขา + มาตรการกันทุจริตการเงิน
-- ต้องรันต่อจาก financial.test.sql (ใช้ตัวช่วยใน schema t และผู้ใช้ owner/mgr/cashier ของสาขาหลัก)
-- =====================================================================

create function t.bchk(p_user text, p_shift uuid, p_key uuid, p_items jsonb, p_discount uuid, p_method text,
                       p_received integer, p_note text default null, p_code text default null) returns uuid
language plpgsql as $$
declare v uuid;
begin
  perform t.login(p_user);
  v := public.checkout_order(p_key, p_shift, p_items, p_discount, p_method, p_received, null, null, p_note, p_code);
  perform t.logout();
  return v;
end $$;

create function t.bsql(p_sql text) returns void language plpgsql as $$ begin execute p_sql; end $$;

-- ---------------------------------------------------------------------
-- B0. เตรียม: ปิดกะที่ค้างอยู่ทั้งหมด (ผลต่าง 0) เปิดการขาย
-- ---------------------------------------------------------------------
do $$
declare r record; v_exp integer;
begin
  perform t.as('owner', 'update public.settings set sales_enabled = true, inventory_enabled = true, variance_tolerance_satang = 0');
  for r in select id from public.shifts where status = 'open' loop
    v_exp := (public.compute_shift_summary(r.id)->>'expected_cash_satang')::integer;
    perform t.login('owner');
    perform public.close_shift(r.id, v_exp);
    perform t.logout();
  end loop;
  perform t.n('ไม่มีกะค้าง', (select count(*) from public.shifts where status = 'open'), 0);
  perform t.n('ข้อมูลเดิมทั้งหมดอยู่สาขาหลัก',
              (select count(*) from public.orders where branch_id <> 'b0000000-0000-4000-8000-000000000001'), 0);
end $$;

-- ---------------------------------------------------------------------
-- B1. สร้างสาขา / ผู้ใช้ประจำสาขา
-- ---------------------------------------------------------------------
do $$
declare v_b uuid; v_mb uuid := gen_random_uuid(); v_cb uuid := gen_random_uuid(); v_x uuid := gen_random_uuid();
begin
  perform t.fails('ผู้จัดการสร้างสาขาไม่ได้', 'mgr', $q$select public.create_branch('BKK2', 'สาขา 2')$q$, 'FORBIDDEN');
  perform t.fails('รหัสสาขาไม่ถูกต้อง', 'owner', $q$select public.create_branch('x', 'สาขา 2')$q$, 'INVALID_INPUT');
  perform t.login('owner');
  v_b := public.create_branch('bkk2', 'สาขา 2');
  perform t.logout();
  insert into t.ids values ('branch2', v_b);
  perform t.s('รหัสสาขาเป็นตัวพิมพ์ใหญ่', (select code from public.branches where id = v_b), 'BKK2');
  perform t.n('สร้างเครื่อง POS ให้สาขาใหม่อัตโนมัติ', (select count(*) from public.registers where branch_id = v_b and active), 1);
  perform t.fails('รหัส/ชื่อสาขาซ้ำไม่ได้', 'owner', $q$select public.create_branch('BKK2', 'อื่น')$q$, 'BRANCH_EXISTS');

  -- พนักงานต้องมีสาขา
  begin
    insert into auth.users(id, email, raw_app_meta_data) values (v_x, 'nobranch@cafe.test', '{"pos_role":"cashier"}');
    raise exception 'FAIL [พนักงานไม่มีสาขาต้องสร้างไม่ได้]';
  exception when others then
    if sqlerrm not like 'BRANCH_REQUIRED%' then raise; end if;
    raise notice 'ok - พนักงานไม่มีสาขาสร้างไม่ได้ [BRANCH_REQUIRED]';
  end;
  begin
    insert into auth.users(id, email, raw_app_meta_data) values (v_x, 'badbranch@cafe.test', '{"pos_role":"cashier","pos_branch":"not-a-uuid"}');
    raise exception 'FAIL [สาขารูปแบบผิดต้องสร้างไม่ได้]';
  exception when others then
    if sqlerrm not like 'BRANCH_REQUIRED%' then raise; end if;
    raise notice 'ok - สาขารูปแบบผิดสร้างไม่ได้ [BRANCH_REQUIRED]';
  end;

  insert into auth.users(id, email, raw_app_meta_data)
    values (v_mb, 'mgr2@cafe.test', jsonb_build_object('pos_role','manager','pos_name','MgrB','pos_branch', v_b));
  insert into auth.users(id, email, raw_app_meta_data)
    values (v_cb, 'cash2@cafe.test', jsonb_build_object('pos_role','cashier','pos_name','CashB','pos_branch', v_b));
  insert into t.ids values ('mgrB', v_mb), ('cashB', v_cb);
  perform t.n('พนักงานสาขา 2 ผูกสาขาถูก', (select count(*) from public.employees where id in (v_mb, v_cb) and branch_id = v_b), 2);
  perform t.n('เจ้าของไม่ผูกสาขา', (select count(*) from public.employees where role = 'owner' and branch_id is not null), 0);
end $$;

-- ---------------------------------------------------------------------
-- B2. เปิดกะแยกสาขา + เลขที่ออเดอร์ต่อสาขา + ขายข้ามสาขาไม่ได้
-- ---------------------------------------------------------------------
do $$
declare
  vb uuid := t.id('branch2'); regA uuid; regB uuid; shA uuid; shB uuid; oA1 uuid; oA2 uuid; oB1 uuid;
  noA1 integer; oOwn uuid;
begin
  select id into regA from public.registers where name = 'POS 1';
  select id into regB from public.registers where branch_id = vb limit 1;

  perform t.fails('แคชเชียร์สาขาอื่นเปิดกะที่เครื่องสาขาอื่นไม่ได้', 'cashier', format('select public.open_shift(%L, 1000)', regB), 'FORBIDDEN_BRANCH');
  perform t.fails('แคชเชียร์สาขา 2 เปิดกะเครื่องสาขาหลักไม่ได้', 'cashB', format('select public.open_shift(%L, 1000)', regA), 'FORBIDDEN_BRANCH');

  perform t.login('cashier'); shA := public.open_shift(regA, 50000); perform t.logout();
  perform t.login('cashB');   shB := public.open_shift(regB, 30000); perform t.logout();
  perform t.s('กะ A อยู่สาขาหลัก', (select branch_id::text from public.shifts where id = shA), 'b0000000-0000-4000-8000-000000000001');
  perform t.s('กะ B อยู่สาขา 2', (select branch_id::text from public.shifts where id = shB), vb::text);
  insert into t.ids values ('shA', shA), ('shB', shB), ('regA', regA), ('regB', regB);

  -- เปิดกะพร้อมกัน 2 สาขาได้ และไม่ระบุกะ → ใช้กะของสาขาตัวเอง
  oA1 := t.bchk('cashier', null, gen_random_uuid(), jsonb_build_array(t.item('Original', 1)), null, 'cash', 1000000);
  perform t.n('กะ A: ออเดอร์เข้ากะ A', (select count(*) from public.orders where id = oA1 and shift_id = shA), 1);
  noA1 := (select order_no from public.orders where id = oA1);
  oB1 := t.bchk('cashB', null, gen_random_uuid(), jsonb_build_array(t.item('Original', 2)), null, 'cash', 1000000);
  perform t.n('สาขา 2: ออเดอร์แรกของวันเลขที่ 1 (นับแยกสาขา)', (select order_no from public.orders where id = oB1), 1);
  perform t.s('ออเดอร์ B อยู่สาขา 2', (select branch_id::text from public.orders where id = oB1), vb::text);
  oA2 := t.bchk('cashier', null, gen_random_uuid(), jsonb_build_array(t.item('Original', 1)), null, 'transfer',
                (select total_satang from public.orders where id = oA1));
  perform t.n('สาขาหลัก: เลขที่ต่อเนื่องของสาขาตัวเอง', (select order_no from public.orders where id = oA2), noA1 + 1);
  insert into t.ids values ('oA1', oA1), ('oA2', oA2), ('oB1', oB1);

  perform t.fails('ใช้กะของสาขาอื่นรับชำระไม่ได้', 'cashier',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), null, %L, 1000000)', shB, 'Original', 'cash'), 'SHIFT_NOT_OPEN');
  perform t.fails('แคชเชียร์สาขา 2 ใช้กะสาขาหลักไม่ได้', 'cashB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), null, %L, 1000000)', shA, 'Original', 'cash'), 'SHIFT_NOT_OPEN');
  perform t.fails('เจ้าของเปิด 2 กะไม่ระบุกะ → ต้องเลือก', 'owner',
    format('select public.checkout_order(gen_random_uuid(), null, jsonb_build_array(t.item(%L, 1)), null, %L, 1000000)', 'Original', 'cash'), 'SHIFT_REQUIRED');
  oOwn := t.bchk('owner', shB, gen_random_uuid(), jsonb_build_array(t.item('Original', 1)), null, 'cash', 1000000);
  perform t.n('เจ้าของระบุกะสาขา 2 ได้', (select count(*) from public.orders where id = oOwn and shift_id = shB), 1);

  -- ทริกเกอร์กันข้อมูลไม่สอดคล้อง (แม้ superuser เขียนตรง)
  perform t.fails('ออเดอร์ที่สาขาไม่ตรงกับกะเขียนไม่ได้', 'postgres',
    format($q$ insert into public.orders(order_no, shift_id, employee_id, subtotal_satang, total_satang, branch_id)
               values (900, %L, %L, 100, 100, %L) $q$, shB, t.id('cashB'), 'b0000000-0000-4000-8000-000000000001'), 'BRANCH_MISMATCH');
  perform t.fails('แก้สาขาของออเดอร์ไม่ได้', 'postgres',
    format('update public.orders set branch_id = %L where id = %L', vb, oA1), 'IMMUTABLE_RECORD');
  perform t.fails('แก้สาขาของกะไม่ได้', 'postgres',
    format('update public.shifts set branch_id = %L where id = %L', vb, shA), 'IMMUTABLE_RECORD');
end $$;

-- ---------------------------------------------------------------------
-- B3. การมองเห็นข้อมูล (RLS) แยกสาขา
-- ---------------------------------------------------------------------
do $$
declare vb uuid := t.id('branch2'); vm constant uuid := 'b0000000-0000-4000-8000-000000000001';
begin
  perform t.login('cashier');
  perform t.n('แคชเชียร์ A เห็นออเดอร์ของสาขาตัวเองเท่านั้น', (select count(*) from public.orders where branch_id <> vm), 0);
  perform t.n('แคชเชียร์ A เห็นรายการชำระของสาขาตัวเองเท่านั้น',
              (select count(*) from public.payments p join public.shifts s on s.id = p.shift_id where s.branch_id <> vm), 0);
  perform t.n('แคชเชียร์ A เห็นกะของสาขาอื่นไม่ได้', (select count(*) from public.shifts where branch_id <> vm), 0);
  perform t.n('แคชเชียร์ A เห็นเครื่องของสาขาอื่นไม่ได้', (select count(*) from public.registers where branch_id <> vm), 0);
  perform t.n('แคชเชียร์ A เห็นเฉพาะสาขาตัวเอง', (select count(*) from public.branches), 1);
  perform t.logout();

  perform t.login('cashB');
  perform t.n('แคชเชียร์ B เห็นเฉพาะออเดอร์สาขา 2', (select count(*) from public.orders where branch_id = vm), 0);
  perform t.n('แคชเชียร์ B เห็นออเดอร์ของสาขาตัวเอง', (select count(*) from public.orders where branch_id = vb), 2);
  perform t.logout();

  perform t.login('mgr');
  perform t.n('ผู้จัดการ A ไม่เห็นออเดอร์สาขา 2', (select count(*) from public.orders where branch_id = vb), 0);
  perform t.n('ผู้จัดการ A ไม่เห็นพนักงานสาขา 2', (select count(*) from public.employees where branch_id = vb), 0);
  perform t.n('ผู้จัดการ A เห็นพนักงานสาขาตัวเอง', (select count(*) from public.employees where branch_id = vm), 2);
  perform t.logout();

  perform t.login('owner');
  perform t.n('เจ้าของเห็นออเดอร์ทั้งสองสาขา', (select count(distinct branch_id) from public.orders), 2);
  perform t.n('เจ้าของเห็นทุกสาขา', (select count(*) from public.branches), 2);
  perform t.logout();
end $$;

-- ---------------------------------------------------------------------
-- B4. เงินเข้า-ออก / คืนเงิน แยกสาขา
-- ---------------------------------------------------------------------
do $$
declare
  vb uuid := t.id('branch2'); shA uuid := t.id('shA'); shB uuid := t.id('shB');
  mA uuid; mB uuid; mT uuid; rB uuid;
begin
  perform t.login('cashier');
  mA := public.record_cash_movement(gen_random_uuid(), 'out', 'cash', 1500, 'ซื้อน้ำแข็ง', null, null);
  perform t.logout();
  perform t.s('เงินออกของ A อยู่สาขาหลัก', (select branch_id::text from public.cash_movements where id = mA), 'b0000000-0000-4000-8000-000000000001');
  perform t.fails('บันทึกเงินเข้ากะสาขาอื่นไม่ได้', 'cashier',
    format('select public.record_cash_movement(gen_random_uuid(), %L, %L, 100, %L, null, %L)', 'in', 'cash', 'x', shB), 'SHIFT_NOT_OPEN');
  perform t.login('cashB');
  mB := public.record_cash_movement(gen_random_uuid(), 'out', 'cash', 2000, 'ซื้อนม', null, null);
  perform t.logout();
  perform t.s('เงินออกของ B อยู่สาขา 2', (select branch_id::text from public.cash_movements where id = mB), vb::text);
  perform t.n('ลิ้นชัก A ไม่ถูกหักจากรายการของ B', (public.compute_shift_summary(shA)->>'cash_out_satang')::integer, 1500);
  perform t.n('ลิ้นชัก B หักเฉพาะรายการของ B', (public.compute_shift_summary(shB)->>'cash_out_satang')::integer, 2000);

  perform t.fails('ผู้จัดการ A กลับรายการของสาขา 2 ไม่ได้', 'mgr',
    format('select public.reverse_cash_movement(gen_random_uuid(), %L, %L)', mB, 'ผิดสาขา'), 'FORBIDDEN_BRANCH');

  -- โอนนอกกะ: สาขาตามผู้บันทึก; เจ้าของต้องระบุสาขา
  perform t.login('mgrB');
  mT := public.record_cash_movement(gen_random_uuid(), 'in', 'transfer', 700, 'ดอกเบี้ย');
  perform t.logout();
  perform t.s('โอนนอกกะ ผู้จัดการ B → สาขา 2', (select branch_id::text from public.cash_movements where id = mT), vb::text);

  -- คืนเงิน
  perform t.fails('ผู้จัดการ A คืนเงินออเดอร์สาขา 2 ไม่ได้', 'mgr',
    format('select public.refund_order(gen_random_uuid(), %L, 100, %L, %L)', t.id('oB1'), 'cash', 'ลูกค้าไม่พอใจ'), 'FORBIDDEN_BRANCH');
  perform t.fails('แคชเชียร์คืนเงินไม่ได้', 'cashB',
    format('select public.refund_order(gen_random_uuid(), %L, 100, %L, %L)', t.id('oB1'), 'cash', 'x'), 'FORBIDDEN');
  perform t.fails('เจ้าของคืนเงินด้วยกะต่างสาขาไม่ได้', 'owner',
    format('select public.refund_order(gen_random_uuid(), %L, 100, %L, %L, %L)', t.id('oB1'), 'cash', 'ผิดกะ', shA), 'BRANCH_MISMATCH');
  perform t.fails('ต้องมีเหตุผล', 'mgrB',
    format('select public.refund_order(gen_random_uuid(), %L, 100, %L, %L)', t.id('oB1'), 'cash', ' '), 'REASON_REQUIRED');

  perform t.as('owner', 'update public.settings set manager_refund_limit_satang = 500');
  perform t.fails('ผู้จัดการคืนเกินวงเงินต้องให้เจ้าของ', 'mgrB',
    format('select public.refund_order(gen_random_uuid(), %L, 501, %L, %L)', t.id('oB1'), 'cash', 'คืนเกินวงเงิน'), 'OWNER_APPROVAL_REQUIRED');
  perform t.login('mgrB');
  rB := public.refund_order(gen_random_uuid(), t.id('oB1'), 500, 'cash', 'ลูกค้าเปลี่ยนใจ');
  perform t.logout();
  perform t.s('คืนเงินอยู่สาขาของออเดอร์', (select branch_id::text from public.refunds where id = rB), vb::text);
  perform t.s('คืนเงินหักลิ้นชักกะ B', (select shift_id::text from public.refunds where id = rB), shB::text);
  perform t.login('owner');
  perform public.refund_order(gen_random_uuid(), t.id('oB1'), 1000, 'cash', 'เจ้าของอนุมัติเกินวงเงิน', shB);
  perform t.logout();
  perform t.n('เจ้าของคืนเกินวงเงินผู้จัดการได้', (select count(*) from public.refunds where order_id = t.id('oB1')), 2);
  perform t.as('owner', 'update public.settings set manager_refund_limit_satang = null');

  perform t.fails('เขียนคืนเงินข้ามสาขาตรงไม่ได้', 'postgres',
    format($q$ insert into public.refunds(order_id, shift_id, amount_satang, method, reason, employee_id, idempotency_key, branch_id)
               values (%L, null, 1, 'transfer', 'x', %L, gen_random_uuid(), %L) $q$, t.id('oB1'), t.id('mgr'), 'b0000000-0000-4000-8000-000000000001'), 'BRANCH_MISMATCH');
end $$;

do $$
begin
  perform t.fails('เจ้าของบันทึกโอนนอกกะโดยไม่ระบุสาขาไม่ได้', 'owner',
    format('select public.record_cash_movement(gen_random_uuid(), %L, %L, 100, %L)', 'in', 'transfer', 'x'), 'SHIFT_REQUIRED');
end $$;

-- ---------------------------------------------------------------------
-- B5. สต็อกแยกสาขา
-- ---------------------------------------------------------------------
do $$
declare vb uuid := t.id('branch2'); vm constant uuid := 'b0000000-0000-4000-8000-000000000001';
  iA uuid; iB uuid; o uuid;
begin
  iA := (select id from public.inventory_items where name = 'นมสด' and branch_id = vm);
  perform t.as('mgrB', $q$ insert into public.inventory_items(name, unit, branch_id) values ('นมสด', 'ml', public.auth_branch_id()) $q$);
  iB := (select id from public.inventory_items where name = 'นมสด' and branch_id = vb);
  perform t.n('ชื่อวัตถุดิบซ้ำข้ามสาขาได้', (select count(*) from public.inventory_items where name = 'นมสด'), 2);
  perform t.fails('ชื่อซ้ำในสาขาเดียวกันไม่ได้', 'mgrB', $q$ insert into public.inventory_items(name, unit, branch_id) values ('นมสด', 'ml', public.auth_branch_id()) $q$, 'duplicate key');
  perform t.fails('ผู้จัดการ B เพิ่มวัตถุดิบเข้าสาขาอื่นไม่ได้', 'mgrB',
    format($q$ insert into public.inventory_items(name, unit, branch_id) values ('ไซรัป', 'ml', %L) $q$, vm), 'new row violates row-level security');
  perform t.fails('ผู้จัดการ A ปรับสต็อกสาขา 2 ไม่ได้', 'mgr', format('select public.adjust_stock(%L, %L, 10)', iB, 'receive'), 'FORBIDDEN_BRANCH');
  perform t.as('mgrB', format('select public.adjust_stock(%L, %L, 5000, %L)', iB, 'receive', 'รับของ'));
  perform t.as('mgrB', format('insert into public.recipes(product_id, inventory_item_id, qty_per_unit) values (%L, %L, 100)', t.pid('Original'), iB));
  perform t.login('mgr');
  perform t.n('ผู้จัดการ A เห็นวัตถุดิบสาขาตัวเองเท่านั้น', (select count(*) from public.inventory_items where branch_id <> vm), 0);
  perform t.logout();

  -- ขายที่สาขา 2 ตัดเฉพาะของสาขา 2 (สูตรของสาขาหลักไม่ถูกตัด)
  perform t.as('owner', format('update public.inventory_items set qty_on_hand = 1000 where id = %L', iA));
  o := t.bchk('cashB', t.id('shB'), gen_random_uuid(), jsonb_build_array(t.item('Original', 3)), null, 'cash', 1000000);
  perform t.n('สาขา 2: ตัดสต็อกสาขา 2', (select qty_on_hand from public.inventory_items where id = iB), 4700);
  perform t.n('สาขา 2: ไม่ตัดสต็อกสาขาหลัก', (select qty_on_hand from public.inventory_items where id = iA), 1000);
end $$;

-- ---------------------------------------------------------------------
-- B6. ส่วนลดต้องอนุมัติ (เหตุผล + รหัสใช้ครั้งเดียว ผูกสาขา/ส่วนลด)
-- ---------------------------------------------------------------------
do $$
declare
  vb uuid := t.id('branch2'); shA uuid := t.id('shA'); shB uuid := t.id('shB');
  d1 uuid; d2 uuid; ap jsonb; code text; code2 text; o uuid; k uuid := gen_random_uuid();
begin
  perform t.as('mgr', $q$ insert into public.discounts(name, kind, value, requires_approval) values ('ลดพิเศษ 10%', 'percent', 1000, true) $q$);
  perform t.as('mgr', $q$ insert into public.discounts(name, kind, value, requires_approval) values ('ลดพิเศษ 20%', 'percent', 2000, true) $q$);
  select id into d1 from public.discounts where name = 'ลดพิเศษ 10%';
  select id into d2 from public.discounts where name = 'ลดพิเศษ 20%';

  perform t.fails('ส่วนลดต้องอนุมัติ: แคชเชียร์ไม่มีรหัส', 'cashB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 1000000)', shB, 'Original', d1, 'cash'), 'DISCOUNT_APPROVAL_REQUIRED');
  perform t.fails('รหัสผิดรูปแบบ', 'cashB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 1000000, null, null, null, %L)', shB, 'Original', d1, 'cash', 'abc'), 'DISCOUNT_APPROVAL_REQUIRED');
  perform t.fails('รหัสที่ไม่มีอยู่จริง', 'cashB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 1000000, null, null, null, %L)', shB, 'Original', d1, 'cash', '000000'), 'APPROVAL_INVALID');
  perform t.fails('แคชเชียร์ขอรหัสอนุมัติเองไม่ได้', 'cashB', format('select public.create_discount_approval(%L, %L)', d1, 'ลูกค้าประจำ'), 'FORBIDDEN');
  perform t.fails('ต้องมีเหตุผลตอนออกรหัส', 'mgrB', format('select public.create_discount_approval(%L, %L)', d1, ' '), 'REASON_REQUIRED');
  perform t.fails('ผู้จัดการ A ออกรหัสให้สาขา 2 ไม่ได้', 'mgr', format('select public.create_discount_approval(%L, %L, %L)', d1, 'x', vb), 'FORBIDDEN_BRANCH');

  perform t.login('mgrB'); ap := public.create_discount_approval(d1, 'ลูกค้าประจำวันเกิด'); perform t.logout();
  code := ap->>'code';
  perform t.n('รหัสอนุมัติ 6 หลัก', (code ~ '^[0-9]{6}$')::int, 1);
  perform t.n('ไม่เก็บรหัสจริงในฐานข้อมูล', (select count(*) from public.approval_codes where code_hash = code), 0);

  perform t.fails('รหัสของสาขา 2 ใช้ที่สาขาหลักไม่ได้', 'cashier',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 1000000, null, null, null, %L)', shA, 'Original', d1, 'cash', code), 'APPROVAL_INVALID');
  perform t.fails('รหัสของส่วนลดอื่นใช้ไม่ได้', 'cashB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 1000000, null, null, null, %L)', shB, 'Original', d2, 'cash', code), 'APPROVAL_INVALID');
  perform t.fails('ชำระไม่สำเร็จ (เงินไม่พอ) ไม่ใช้รหัสทิ้ง', 'cashB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 100, null, null, null, %L)', shB, 'Original', d1, 'cash', code), 'INSUFFICIENT_PAYMENT');
  perform t.n('รหัสยังไม่ถูกใช้หลังชำระล้มเหลว', (select count(*) from public.approval_codes where used_at is null and branch_id = vb), 1);

  o := t.bchk('cashB', shB, k, jsonb_build_array(t.item('Original', 2)), d1, 'cash', 1000000, null, code);
  perform t.n('ส่วนลดถูกใช้', (select discount_satang > 0 from public.orders where id = o)::int, 1);
  perform t.s('หมายเหตุออเดอร์ = เหตุผลที่ผู้จัดการให้', (select note from public.orders where id = o), 'ลูกค้าประจำวันเกิด');
  perform t.n('รหัสถูกผูกกับออเดอร์', (select count(*) from public.approval_codes where used_order_id = o and used_by = t.id('cashB')), 1);
  perform t.n('audit บันทึกผู้อนุมัติ',
    (select count(*) from public.audit_logs where action = 'checkout' and entity_id = o::text and details ? 'approved_by'
        and details->>'approved_by' = t.id('mgrB')::text), 1);
  -- ส่งซ้ำด้วย key เดิม → ได้ออเดอร์เดิม ไม่ใช้รหัสซ้ำ
  perform t.s('ส่งซ้ำ key เดิมได้ออเดอร์เดิม',
    t.bchk('cashB', shB, k, jsonb_build_array(t.item('Original', 2)), d1, 'cash', 1000000, null, code)::text, o::text);
  perform t.fails('ใช้รหัสซ้ำกับออเดอร์ใหม่ไม่ได้', 'cashB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 1000000, null, null, null, %L)', shB, 'Original', d1, 'cash', code), 'APPROVAL_INVALID');

  -- รหัสหมดอายุ
  perform t.login('mgrB'); ap := public.create_discount_approval(d1, 'ทดสอบหมดอายุ'); perform t.logout();
  code2 := ap->>'code';
  update public.approval_codes set expires_at = now() - interval '1 minute' where id = (ap->>'approval_id')::uuid;
  perform t.fails('รหัสหมดอายุใช้ไม่ได้', 'cashB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 1000000, null, null, null, %L)', shB, 'Original', d1, 'cash', code2), 'APPROVAL_INVALID');

  -- ผู้จัดการ/เจ้าของใช้ส่วนลดเองต้องมีเหตุผล
  perform t.fails('ผู้จัดการใช้ส่วนลดที่ต้องอนุมัติต้องมีเหตุผล', 'mgrB',
    format('select public.checkout_order(gen_random_uuid(), %L, jsonb_build_array(t.item(%L, 1)), %L, %L, 1000000)', shB, 'Original', d1, 'cash'), 'DISCOUNT_REASON_REQUIRED');
  o := t.bchk('mgrB', shB, gen_random_uuid(), jsonb_build_array(t.item('Original', 1)), d1, 'cash', 1000000, 'ชดเชยลูกค้ารอนาน');
  perform t.s('ผู้จัดการใช้ส่วนลดพร้อมเหตุผล', (select note from public.orders where id = o), 'ชดเชยลูกค้ารอนาน');

  -- ส่วนลดปกติ (ไม่ตั้งว่าต้องอนุมัติ) ยังใช้ได้เหมือนเดิม
  perform t.as('mgr', $q$ insert into public.discounts(name, kind, value) values ('ลดทั่วไป', 'fixed', 500) $q$);
  o := t.bchk('cashB', shB, gen_random_uuid(), jsonb_build_array(t.item('Original', 1)), (select id from public.discounts where name = 'ลดทั่วไป'), 'cash', 1000000);
  perform t.n('ส่วนลดปกติไม่ต้องขออนุมัติ', (select discount_satang from public.orders where id = o), 500);

  -- ผ่านฟังก์ชันสมาชิก (ส่งรหัสต่อให้)
  perform t.login('mgrB'); ap := public.create_discount_approval(d2, 'ทดสอบผ่านสมาชิก'); perform t.logout();
  perform t.login('cashB');
  o := public.checkout_member_order(gen_random_uuid(), shB, jsonb_build_array(t.item('Original', 1)), d2, 'cash', 1000000, null, null, null, null, ap->>'code');
  perform t.logout();
  perform t.n('checkout_member_order ส่งรหัสอนุมัติต่อได้', (select count(*) from public.approval_codes where used_order_id = o), 1);

  perform t.fails('แคชเชียร์อ่านรหัสอนุมัติตรงไม่ได้', 'cashB', 'select * from public.approval_codes', 'permission denied');
end $$;

-- ---------------------------------------------------------------------
-- B7. ปิดกะแบบนับเงินปิดตา + ตรวจผลต่างเงินสด + แยกหน้าที่
-- ---------------------------------------------------------------------
do $$
declare
  vb uuid := t.id('branch2'); shA uuid := t.id('shA'); shB uuid := t.id('shB');
  s jsonb; exp integer;
begin
  -- ดูสรุปกะแบบปิดตา
  perform t.login('cashB');
  s := public.get_shift_summary(shB);
  perform t.logout();
  perform t.n('แคชเชียร์ไม่เห็นยอดเงินสดที่คาดไว้ระหว่างกะ', (s ? 'expected_cash_satang')::int, 0);
  perform t.n('แคชเชียร์ไม่เห็นยอดขายเงินสดระหว่างกะ', (s ? 'cash_sales_satang')::int, 0);
  perform t.n('แคชเชียร์เห็นจำนวนออเดอร์ได้', ((s->>'order_count')::int > 0)::int, 1);
  perform t.login('mgrB'); s := public.get_shift_summary(shB); perform t.logout();
  perform t.n('ผู้จัดการเห็นยอดเงินสดที่คาดไว้', (s ? 'expected_cash_satang')::int, 1);
  perform t.fails('ผู้จัดการ A ดูสรุปกะสาขา 2 ไม่ได้', 'mgr', format('select public.get_shift_summary(%L)', shB), 'FORBIDDEN_BRANCH');
  perform t.fails('แคชเชียร์ A ดูสรุปกะสาขา 2 ไม่ได้', 'cashier', format('select public.get_shift_summary(%L)', shB), 'FORBIDDEN_BRANCH');
  perform t.fails('ปิดกะสาขาอื่นไม่ได้', 'cashier', format('select public.close_shift(%L, 1000)', shB), 'FORBIDDEN_BRANCH');

  exp := (public.compute_shift_summary(shB)->>'expected_cash_satang')::integer;

  -- เกณฑ์ผลต่าง 500 สตางค์: ขาด 300 ไม่เข้าคิวตรวจ
  perform t.as('owner', 'update public.settings set variance_tolerance_satang = 500');
  perform t.login('mgrB');
  s := public.close_shift(shB, exp - 300, 'ปิดกะโดยผู้จัดการ');
  perform t.logout();
  perform t.n('ผลต่างไม่เกินเกณฑ์ → ไม่ต้องตรวจ', (select count(*) from public.shift_reviews where shift_id = shB), 0);
  perform t.n('ผลต่างถูกบันทึกในกะ', (select variance_satang from public.shifts where id = shB), -300);
  perform t.n('ผู้จัดการเห็นผลต่างตอนปิดกะ', (s->>'variance_satang')::int, -300);
  perform t.n('ผู้จัดการเห็น needs_review = false', (s->>'needs_review')::boolean::int, 0);

  -- กะใหม่สาขา 2: แคชเชียร์ปิดแบบนับขาดเกินเกณฑ์
  perform t.login('cashB'); shB := public.open_shift(t.id('regB'), 10000); perform t.logout();
  update t.ids set id = shB where name = 'shB';
  perform t.bchk('cashB', shB, gen_random_uuid(), jsonb_build_array(t.item('Original', 1)), null, 'cash', 1000000);
  exp := (public.compute_shift_summary(shB)->>'expected_cash_satang')::integer;
  perform t.login('cashB');
  s := public.close_shift(shB, exp - 900);
  perform t.logout();
  perform t.n('แคชเชียร์ไม่ได้รับ variance กลับมา', (s ? 'variance_satang')::int, 0);
  perform t.n('แคชเชียร์ไม่ได้รับ expected กลับมา', (s ? 'expected_cash_satang')::int, 0);
  perform t.n('แคชเชียร์ทราบแค่ว่าต้องตรวจ', (s->>'needs_review')::boolean::int, 1);
  perform t.n('สร้างคิวตรวจ pending', (select count(*) from public.shift_reviews where shift_id = shB and status = 'pending' and variance_satang = -900), 1);
  perform t.n('คิวตรวจอยู่สาขา 2', (select count(*) from public.shift_reviews where shift_id = shB and branch_id = vb), 1);
  perform t.login('cashB');
  perform t.n('แคชเชียร์เห็นกะที่ปิดแล้วไม่ได้ (ในนามแคชเชียร์)', (select count(*) from public.shifts where id = shB), 0);
  perform t.n('แคชเชียร์เห็นคิวตรวจไม่ได้', (select count(*) from public.shift_reviews), 0);
  perform t.logout();

  perform t.fails('ปิดกะแล้วห้ามแก้', 'postgres', format('update public.shifts set close_note = %L where id = %L', 'x', shB), 'IMMUTABLE_RECORD');
  perform t.fails('แคชเชียร์ตรวจผลต่างเองไม่ได้', 'cashB', format('select public.review_shift_variance(%L, %L)', shB, 'ok'), 'FORBIDDEN');
  perform t.fails('ผู้จัดการ A ตรวจกะสาขา 2 ไม่ได้', 'mgr', format('select public.review_shift_variance(%L, %L)', shB, 'ok'), 'FORBIDDEN_BRANCH');
  perform t.fails('ต้องมีหมายเหตุ', 'mgrB', format('select public.review_shift_variance(%L, %L)', shB, ' '), 'REASON_REQUIRED');
  perform t.login('mgrB'); perform public.review_shift_variance(shB, 'นับซ้ำแล้ว เงินทอนขาดจริง'); perform t.logout();
  perform t.n('ตรวจแล้ว', (select count(*) from public.shift_reviews where shift_id = shB and status = 'reviewed' and note is not null), 1);
  perform t.fails('ตรวจซ้ำไม่ได้', 'owner', format('select public.review_shift_variance(%L, %L)', shB, 'อีกครั้ง'), 'ALREADY_REVIEWED');
  perform t.fails('แก้ผลตรวจแล้วไม่ได้', 'postgres', format('update public.shift_reviews set note = %L where shift_id = %L', 'แก้', shB), 'IMMUTABLE_RECORD');
  perform t.fails('ลบผลตรวจไม่ได้', 'postgres', 'delete from public.shift_reviews', 'IMMUTABLE_RECORD');

  -- แยกหน้าที่: ผู้จัดการที่ปิดกะเองตรวจเองไม่ได้ (เจ้าของตรวจได้)
  perform t.login('mgrB'); shB := public.open_shift(t.id('regB'), 10000); perform t.logout();
  update t.ids set id = shB where name = 'shB';
  perform t.bchk('mgrB', shB, gen_random_uuid(), jsonb_build_array(t.item('Original', 1)), null, 'cash', 1000000);
  exp := (public.compute_shift_summary(shB)->>'expected_cash_satang')::integer;
  perform t.login('mgrB'); perform public.close_shift(shB, exp + 1200); perform t.logout();
  perform t.n('เงินเกินก็ต้องตรวจ', (select count(*) from public.shift_reviews where shift_id = shB and variance_satang = 1200), 1);
  perform t.fails('ผู้จัดการตรวจกะที่ตัวเองปิดไม่ได้', 'mgrB', format('select public.review_shift_variance(%L, %L)', shB, 'ตรวจเอง'), 'SELF_REVIEW_NOT_ALLOWED');
  perform t.login('owner'); perform public.review_shift_variance(shB, 'เจ้าของตรวจแล้ว'); perform t.logout();
  perform t.n('เจ้าของตรวจได้', (select count(*) from public.shift_reviews where shift_id = shB and status = 'reviewed'), 1);

  -- ผลต่าง 0 ไม่สร้างคิวตรวจ
  exp := (public.compute_shift_summary(shA)->>'expected_cash_satang')::integer;
  perform t.login('cashier'); perform public.close_shift(shA, exp); perform t.logout();
  perform t.n('ปิดกะนับตรงไม่สร้างคิวตรวจ', (select count(*) from public.shift_reviews where shift_id = shA), 0);
end $$;

-- ---------------------------------------------------------------------
-- B8. รายงาน/ความผิดปกติ แยกสาขา
-- ---------------------------------------------------------------------
do $$
declare vb uuid := t.id('branch2'); vm constant uuid := 'b0000000-0000-4000-8000-000000000001';
  r jsonb; n_all integer; n_a integer; n_b integer; i integer; shB uuid;
begin
  perform t.login('owner'); r := public.sales_report(public.bkk_today(), public.bkk_today()); perform t.logout();
  n_all := (r->'summary'->>'order_count')::int;
  perform t.login('owner'); r := public.sales_report(public.bkk_today(), public.bkk_today(), vb); perform t.logout();
  n_b := (r->'summary'->>'order_count')::int;
  perform t.login('owner'); r := public.sales_report(public.bkk_today(), public.bkk_today(), vm); perform t.logout();
  n_a := (r->'summary'->>'order_count')::int;
  perform t.n('รายงานรวม = สาขาหลัก + สาขา 2', n_all, n_a + n_b);
  perform t.n('รายงานสาขา 2 ตรงกับตาราง', n_b, (select count(*) from public.orders where branch_id = vb and business_date = public.bkk_today()));

  perform t.login('mgr'); r := public.sales_report(public.bkk_today(), public.bkk_today()); perform t.logout();
  perform t.n('ผู้จัดการ A เห็นเฉพาะสาขาตัวเองในรายงานรวม', (r->'summary'->>'order_count')::int, n_a);
  perform t.fails('ผู้จัดการ A ขอรายงานสาขา 2 ไม่ได้', 'mgr',
    format('select public.sales_report(%L, %L, %L)', public.bkk_today(), public.bkk_today(), vb), 'FORBIDDEN_BRANCH');
  perform t.fails('แคชเชียร์ดูรายงานไม่ได้', 'cashB', format('select public.sales_report(%L, %L)', public.bkk_today(), public.bkk_today()), 'FORBIDDEN');

  -- ภาพรวมสาขา
  perform t.login('owner'); r := public.branch_overview(public.bkk_today(), public.bkk_today()); perform t.logout();
  perform t.n('เจ้าของเห็นภาพรวม 2 สาขา', jsonb_array_length(r), 2);
  perform t.login('mgr'); r := public.branch_overview(public.bkk_today(), public.bkk_today()); perform t.logout();
  perform t.n('ผู้จัดการเห็นภาพรวมสาขาเดียว', jsonb_array_length(r), 1);
  perform t.fails('แคชเชียร์ดูภาพรวมสาขาไม่ได้', 'cashB', format('select public.branch_overview(%L, %L)', public.bkk_today(), public.bkk_today()), 'FORBIDDEN');

  -- ความผิดปกติ: เปิดกะใหม่ ขาย 3 ออเดอร์ แล้วให้ผู้จัดการ B คืนเงิน 3 ครั้ง
  perform t.login('cashB'); shB := public.open_shift(t.id('regB'), 10000); perform t.logout();
  update t.ids set id = shB where name = 'shB';
  for i in 1..3 loop
    perform t.bchk('cashB', shB, gen_random_uuid(), jsonb_build_array(t.item('Original', 1)), null, 'cash', 1000000);
  end loop;
  perform t.login('mgrB');
  for i in 1..3 loop
    perform public.refund_order(gen_random_uuid(), (select id from public.orders where shift_id = shB order by created_at offset i - 1 limit 1),
                                100, 'cash', 'ทดสอบคืนเงินซ้ำ', shB);
  end loop;
  perform t.logout();

  perform t.login('owner'); r := public.anomaly_report(public.bkk_today(), public.bkk_today()); perform t.logout();
  perform t.n('รายงานผิดปกติ: ผู้จัดการ B คืนเงินถี่',
    (select count(*) from jsonb_array_elements(r->'employees') e
      where e->>'employee_id' = t.id('mgrB')::text and e->'flags' ? 'refund_heavy'), 1);
  perform t.n('รายงานผิดปกติ: แคชเชียร์ B มีกะเงินไม่ตรง',
    (select count(*) from jsonb_array_elements(r->'employees') e
      where e->>'employee_id' = t.id('cashB')::text and e->'flags' ? 'variance'), 1);
  perform t.n('รายงานผิดปกติ: เหลือคิวรอตรวจเฉพาะกะสาขาหลักจากเทสต์การเงิน (-210)', jsonb_array_length(r->'pending_reviews'), 1);
  perform t.login('mgr'); r := public.anomaly_report(public.bkk_today(), public.bkk_today()); perform t.logout();
  perform t.n('ผู้จัดการ A ไม่เห็นพนักงานสาขา 2 ในรายงานผิดปกติ',
    (select count(*) from jsonb_array_elements(r->'employees') e where e->>'employee_id' in (t.id('mgrB')::text, t.id('cashB')::text)), 0);
  perform t.fails('ผู้จัดการ A ขอรายงานผิดปกติสาขา 2 ไม่ได้', 'mgr',
    format('select public.anomaly_report(%L, %L, %L)', public.bkk_today(), public.bkk_today(), vb), 'FORBIDDEN_BRANCH');
  perform t.fails('แคชเชียร์ดูรายงานผิดปกติไม่ได้', 'cashB', format('select public.anomaly_report(%L, %L)', public.bkk_today(), public.bkk_today()), 'FORBIDDEN');
end $$;

-- ---------------------------------------------------------------------
-- B9. จัดการสาขา/พนักงาน + สิทธิ์เขียนตรง
-- ---------------------------------------------------------------------
do $$
declare vb uuid := t.id('branch2'); vm constant uuid := 'b0000000-0000-4000-8000-000000000001';
begin
  perform t.fails('ย้ายสาขาพนักงานที่มีกะเปิดอยู่ไม่ได้', 'owner',
    format('update public.employees set branch_id = %L where id = %L', vm, t.id('cashB')), 'EMPLOYEE_HAS_OPEN_SHIFT');
  perform t.fails('ปิดสาขาที่มีกะเปิดอยู่ไม่ได้', 'owner', format('select public.set_branch_active(%L, false)', vb), 'BRANCH_HAS_OPEN_SHIFT');
  perform t.fails('ปิดสาขาหลักไม่ได้', 'owner', format('select public.set_branch_active(%L, false)', vm), 'MAIN_BRANCH_REQUIRED');
  perform t.fails('ผู้จัดการปิดสาขาไม่ได้', 'mgrB', format('select public.set_branch_active(%L, false)', vb), 'FORBIDDEN');

  -- ปิดกะ B แล้วย้ายสาขาพนักงานได้ ผู้จัดการแก้สาขาตัวเองไม่ได้
  perform t.login('owner');
  perform public.close_shift(t.id('shB'), (select (public.compute_shift_summary(t.id('shB'))->>'expected_cash_satang')::int));
  perform t.logout();
  perform t.fails('เจ้าของก็ปิดสาขาที่ยังมีพนักงานไม่ได้', 'owner', format('select public.set_branch_active(%L, false)', vb), 'BRANCH_HAS_STAFF');
  perform t.as('owner', format('update public.employees set branch_id = %L where id = %L', vm, t.id('cashB')));
  perform t.s('เจ้าของย้ายพนักงานข้ามสาขาได้เมื่อไม่มีกะ', (select branch_id::text from public.employees where id = t.id('cashB')), vm::text);
  perform t.as('owner', format('update public.employees set branch_id = %L where id = %L', vb, t.id('cashB')));
  perform t.as('mgr', format('update public.employees set branch_id = %L where id = %L', vb, t.id('cashier')));
  perform t.s('ผู้จัดการย้ายสาขาให้ใครไม่ได้ (RLS)', (select branch_id::text from public.employees where id = t.id('cashier')), vm::text);
  perform t.fails('พนักงานที่ใช้งานต้องมีสาขา', 'postgres',
    format('update public.employees set branch_id = null where id = %L', t.id('mgrB')), 'new row for relation');

  -- เขียนตรงไม่ได้
  perform t.fails('เจ้าของเพิ่มสาขาตรงไม่ได้', 'owner', $q$insert into public.branches(code, name) values ('ZZ', 'zz')$q$, 'permission denied');
  perform t.fails('เจ้าของแก้รหัสสาขาตรงไม่ได้', 'owner', $q$update public.branches set code = 'ZZ'$q$, 'permission denied');
  perform t.fails('เขียนรหัสอนุมัติตรงไม่ได้', 'owner', $q$delete from public.approval_codes$q$, 'permission denied');
  perform t.fails('เขียนคิวตรวจตรงไม่ได้', 'owner', $q$update public.shift_reviews set note = 'x'$q$, 'permission denied');
  perform t.as('owner', format('update public.branches set name = %L where id = %L', 'สาขา 2 (ใหม่)', vb));
  perform t.s('เจ้าของเปลี่ยนชื่อสาขาได้', (select name from public.branches where id = vb), 'สาขา 2 (ใหม่)');
  perform t.as('mgrB', format('update public.branches set name = %L where id = %L', 'แก้เอง', vb));
  perform t.s('ผู้จัดการเปลี่ยนชื่อสาขาไม่ได้ (RLS)', (select name from public.branches where id = vb), 'สาขา 2 (ใหม่)');

  -- anon เรียกฟังก์ชันใหม่ไม่ได้
  perform t.fails('anon: create_branch', 'postgres', $q$ set local role anon; select public.create_branch('AA', 'aa') $q$, 'permission denied');
  perform t.fails('anon: anomaly_report', 'postgres', $q$ set local role anon; select public.anomaly_report(current_date, current_date) $q$, 'permission denied');
  perform t.fails('authenticated: _assert_branch ภายใน', 'owner', $q$ select public._assert_branch(null) $q$, 'permission denied');
end $$;

-- ปิดสาขา 2 หลังย้ายพนักงานออก ใช้งานต่อไม่ได้
do $$
declare vb uuid := t.id('branch2'); vm constant uuid := 'b0000000-0000-4000-8000-000000000001';
begin
  update public.employees set active = false where branch_id = vb;
  perform t.as('owner', format('select public.set_branch_active(%L, false)', vb));
  perform t.n('ปิดสาขาแล้ว', (select count(*) from public.branches where id = vb and not active), 1);
  perform t.fails('สาขาที่ปิดเปิดกะไม่ได้', 'owner', format('select public.open_shift(%L, 100)', t.id('regB')), 'BRANCH_INACTIVE');
  perform t.as('owner', format('select public.set_branch_active(%L, true)', vb));
end $$;

select 'ALL BRANCH ASSERTIONS PASSED' as result;
