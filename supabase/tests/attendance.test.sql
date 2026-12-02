-- =====================================================================
-- ทดสอบ 0007: ลงเวลาเข้า-ออกงาน
-- ต้องรันต่อจาก branches.test.sql (ใช้ผู้ใช้ cashB/mgrB ของสาขา 2 และผู้ใช้สาขาหลัก)
-- หมายเหตุ: now() คงที่ภายในทรานแซกชัน → แต่ละการลงเวลาแยกเป็น DO block ของตัวเอง
-- =====================================================================

-- เตรียม: เปิดใช้งานผู้ใช้/สาขาที่ branches.test.sql อาจปิดไว้ และปิดกะที่ค้าง
update public.branches set active = true;
update public.employees set active = true where id in (t.id('cashB'), t.id('mgrB'));

-- A1. ค่าเริ่มต้น: ยังไม่บังคับลงเวลา → เปิดกะได้เหมือนเดิม
do $$
declare v uuid; v_exp integer;
begin
  perform t.n('ค่าเริ่มต้น require_clock_in = false', (select case when require_clock_in then 1 else 0 end from public.settings), 0);
  perform t.login('cashB'); v := public.open_shift(t.id('regB'), 5000); perform t.logout();
  v_exp := (public.compute_shift_summary(v)->>'expected_cash_satang')::integer;
  perform t.login('cashB'); perform public.close_shift(v, v_exp); perform t.logout();
  perform t.n('ไม่ได้ลงเวลาก็เปิดกะได้เมื่อยังไม่เปิดใช้เงื่อนไข', (select count(*) from public.shifts where id = v and status = 'closed'), 1);
end $$;

update public.settings set require_clock_in = true;

-- A2. เปิดใช้เงื่อนไข: ไม่ได้เข้างาน → เปิดกะไม่ได้
select t.fails('ยังไม่ลงเวลาเข้างาน เปิดกะไม่ได้', 'cashB', format('select public.open_shift(%L, 1000)', t.id('regB')), 'NOT_CLOCKED_IN');
select t.fails('ออกงานทั้งที่ยังไม่เข้างานไม่ได้', 'cashB', $q$select public.clock_punch('out', 'p/x.jpg')$q$, 'NOT_CLOCKED_IN');
select t.fails('ต้องมีรูป', 'cashB', $q$select public.clock_punch('in', '')$q$, 'PHOTO_REQUIRED');
select t.fails('ชนิดไม่ถูกต้อง', 'cashB', $q$select public.clock_punch('x', 'p/x.jpg')$q$, 'INVALID_INPUT');
select t.fails('เจ้าของลงเวลาไม่ได้', 'owner', $q$select public.clock_punch('in', 'p/x.jpg')$q$, 'FORBIDDEN');
select t.fails('anon ลงเวลาไม่ได้', 'postgres', $q$set local role anon; select public.clock_punch('in', 'p/x.jpg')$q$, 'permission denied');

-- A3. เข้างาน
do $$ begin perform t.login('cashB'); perform public.clock_punch('in', 'p/in1.jpg'); perform t.logout(); end $$;
select t.fails('เข้างานซ้ำไม่ได้', 'cashB', $q$select public.clock_punch('in', 'p/in2.jpg')$q$, 'ALREADY_CLOCKED_IN');

-- A4. เข้างานแล้ว เปิดกะได้; ออกงานตอนมีกะค้างไม่ได้
do $$
declare v uuid;
begin
  perform t.login('cashB'); v := public.open_shift(t.id('regB'), 5000); perform t.logout();
  insert into t.ids values ('attShift', v);
  perform t.n('เข้างานแล้วเปิดกะได้', (select count(*) from public.shifts where id = v and status = 'open'), 1);
end $$;
select t.fails('มีกะค้าง ออกงานไม่ได้', 'cashB', $q$select public.clock_punch('out', 'p/out0.jpg')$q$, 'EMPLOYEE_HAS_OPEN_SHIFT');

do $$
declare v_exp integer;
begin
  v_exp := (public.compute_shift_summary(t.id('attShift'))->>'expected_cash_satang')::integer;
  perform t.login('cashB'); perform public.close_shift(t.id('attShift'), v_exp); perform t.logout();
end $$;

-- A5. ออกงาน
do $$ begin perform t.login('cashB'); perform public.clock_punch('out', 'p/out1.jpg'); perform t.logout(); end $$;
select t.fails('ออกงานซ้ำไม่ได้', 'cashB', $q$select public.clock_punch('out', 'p/out2.jpg')$q$, 'NOT_CLOCKED_IN');
select t.fails('ออกงานแล้ว เปิดกะไม่ได้อีก', 'cashB', format('select public.open_shift(%L, 1000)', t.id('regB')), 'NOT_CLOCKED_IN');

-- A6. ข้อมูลของตัวเอง
do $$
declare r jsonb;
begin
  perform t.login('cashB'); r := public.my_attendance(); perform t.logout();
  perform t.s('สถานะหลังออกงาน', r->>'status', 'out');
  perform t.n('มี 1 รอบทำงาน', jsonb_array_length(r->'sessions'), 1);
  perform t.n('can_clock', case when (r->>'can_clock')::boolean then 1 else 0 end, 1);
  perform t.login('owner'); r := public.my_attendance(); perform t.logout();
  perform t.n('เจ้าของ can_clock = false', case when (r->>'can_clock')::boolean then 1 else 0 end, 0);
end $$;

-- A7. ประวัติแก้/ลบไม่ได้
select t.fails('แก้ไขเวลาไม่ได้', 'postgres', $q$update public.attendance_events set at = now()$q$, 'IMMUTABLE_RECORD');
select t.fails('ลบประวัติไม่ได้', 'postgres', $q$delete from public.attendance_events$q$, 'IMMUTABLE_RECORD');
select t.fails('พนักงานเขียนตรงไม่ได้', 'cashB', $q$insert into public.attendance_events(employee_id, branch_id, kind, created_by) select id, branch_id, 'in', id from public.employees where id = auth.uid()$q$, 'permission denied');

-- A8. การมองเห็น (RLS)
do $$
begin
  perform t.login('cashB');   perform t.n('พนักงานเห็นของตัวเอง', (select count(*) from public.attendance_events), 2); perform t.logout();
  perform t.login('cashier'); perform t.n('พนักงานสาขาอื่นไม่เห็น', (select count(*) from public.attendance_events), 0); perform t.logout();
  perform t.login('mgr');     perform t.n('ผู้จัดการสาขาอื่นไม่เห็น', (select count(*) from public.attendance_events), 0); perform t.logout();
  perform t.login('mgrB');    perform t.n('ผู้จัดการสาขาตัวเองเห็น', (select count(*) from public.attendance_events), 2); perform t.logout();
  perform t.login('owner');   perform t.n('เจ้าของเห็นทั้งหมด', (select count(*) from public.attendance_events), 2); perform t.logout();
  perform t.login('cashB');   perform t.n('พนักงานอ่าน path รูปตรงไม่ได้', (select count(*) from public.attendance_photos), 0); perform t.logout();
  perform t.login('mgrB');    perform t.n('ผู้จัดการอ่าน path รูปของสาขาตัวเอง', (select count(*) from public.attendance_photos), 2); perform t.logout();
end $$;

-- A9. รายการแก้ไข (ลืมกดเข้า/ออกงาน)
select t.fails('แคชเชียร์แก้เวลาไม่ได้', 'cashB', format('select public.add_attendance_correction(%L, ''in'', now(), ''x'')', t.id('cashB')), 'FORBIDDEN');
select t.fails('ผู้จัดการสาขาอื่นแก้ไม่ได้', 'mgr', format('select public.add_attendance_correction(%L, ''in'', now(), ''x'')', t.id('cashB')), 'FORBIDDEN_BRANCH');
select t.fails('ต้องมีเหตุผล', 'mgrB', format('select public.add_attendance_correction(%L, ''in'', now(), '' '')', t.id('cashB')), 'REASON_REQUIRED');
select t.fails('เวลาในอนาคตไม่ได้', 'mgrB', format('select public.add_attendance_correction(%L, ''in'', now() + interval ''1 hour'', ''x'')', t.id('cashB')), 'INVALID_INPUT');
select t.fails('ลำดับต้องสลับ (ออกซ้ำ)', 'mgrB', format('select public.add_attendance_correction(%L, ''out'', now(), ''x'')', t.id('cashB')), 'INVALID_INPUT');
select t.fails('แก้เวลาตัวเองไม่ได้', 'mgrB', format('select public.add_attendance_correction(%L, ''in'', now(), ''x'')', t.id('mgrB')), 'FORBIDDEN');
do $$
declare v uuid;
begin
  perform t.login('mgrB'); v := public.add_attendance_correction(t.id('cashB'), 'in', now(), 'ลืมกดเข้างาน'); perform t.logout();
  perform t.n('ผู้จัดการเพิ่มรายการแก้ไขได้', (select count(*) from public.attendance_events where id = v and created_by = t.id('mgrB')), 1);
  perform t.n('บันทึก audit', (select count(*) from public.audit_logs where action = 'attendance_correction'), 1);
end $$;
select t.fails('หลังแก้เป็นเข้างานแล้ว แก้เข้าซ้ำไม่ได้', 'mgrB', format('select public.add_attendance_correction(%L, ''in'', now(), ''x'')', t.id('cashB')), 'INVALID_INPUT');

-- A10. รายงาน
do $$
declare r jsonb;
begin
  perform t.login('mgrB');
  r := public.attendance_report(current_date - 1, current_date + 1, null);
  perform t.logout();
  perform t.n('รายงานมีพนักงาน 1 คน', jsonb_array_length(r->'employees'), 1);
  perform t.n('รายงานมี 3 เหตุการณ์', jsonb_array_length(r->'employees'->0->'events'), 3);
  perform t.s('รายงานคืน path รูป', r->'employees'->0->'events'->0->>'photo_path', 'p/in1.jpg');
  perform t.login('mgr');
  r := public.attendance_report(current_date - 1, current_date + 1, null);
  perform t.logout();
  perform t.n('ผู้จัดการสาขาอื่นไม่เห็นพนักงานสาขา 2', jsonb_array_length(r->'employees'), 0);
end $$;
select t.fails('ดูรายงานสาขาอื่นไม่ได้', 'mgr', format('select public.attendance_report(current_date, current_date, %L)', t.id('branch2')), 'FORBIDDEN_BRANCH');
select t.fails('แคชเชียร์ดูรายงานไม่ได้', 'cashB', $q$select public.attendance_report(current_date, current_date, null)$q$, 'FORBIDDEN');

-- A11. ลบรูปเก่า: เฉพาะ service_role
select t.fails('ผู้ใช้เรียกฟังก์ชันลบรูปไม่ได้', 'mgrB', $q$select * from public.attendance_photos_due(0)$q$, 'permission denied');
do $$
declare v_ids uuid[]; v_n integer; r jsonb;
begin
  perform t.n('ไม่ถึงกำหนด 7 วัน → ไม่มีรูปครบกำหนด', (select count(*) from public.attendance_photos_due(7)), 0);
  select array_agg(event_id) into v_ids from public.attendance_photos_due(0);
  perform t.n('มีรูปครบกำหนด (ทดสอบด้วย 0 วัน)', coalesce(array_length(v_ids, 1), 0), 2);
  v_n := public.attendance_photos_mark_deleted(v_ids);
  perform t.n('ทำเครื่องหมายลบ 2 รูป', v_n, 2);
  perform t.n('ทำซ้ำไม่นับซ้ำ', public.attendance_photos_mark_deleted(v_ids), 0);
  perform t.login('mgrB'); r := public.attendance_report(current_date - 1, current_date + 1, null); perform t.logout();
  perform t.s('รายงานไม่คืน path ของรูปที่ลบแล้ว', r->'employees'->0->'events'->0->>'photo_path', null);
  perform t.n('รายงานบอกว่ารูปถูกลบ', case when (r->'employees'->0->'events'->0->>'photo_deleted')::boolean then 1 else 0 end, 1);
  perform t.n('ประวัติเวลายังอยู่ครบ', (select count(*) from public.attendance_events), 3);
end $$;

-- เก็บกวาด: ปิดเงื่อนไขกลับเป็นค่าเริ่มต้น
update public.settings set require_clock_in = false;
select 'ALL ATTENDANCE ASSERTIONS PASSED' as result;
