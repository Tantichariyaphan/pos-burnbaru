-- 0013: รหัสใช้คูปอง (รันต่อจาก financial.test.sql)
create function t.svcj(p_sql text) returns jsonb language plpgsql as $$
declare v jsonb;
begin
  execute 'set local role service_role'; execute p_sql into v; execute 'reset role'; return v;
end $$;

do $$
declare c1 uuid; c2 uuid; k1 uuid; k2 uuid; a jsonb; b jsonb; r jsonb;
begin
  insert into public.customers(name) values ('ลูกค้า A') returning id into c1;
  insert into public.customers(name) values ('ลูกค้า B') returning id into c2;
  insert into public.customer_line_links(customer_id, line_user_id) values (c1, 'Uaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1'), (c2, 'Ubbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb2');
  insert into public.member_coupons(code, customer_id, source, title, expires_at) values ('AAAAAAAAAAAA', c1, 'manual', 'ลด 10 บาท', now() + interval '10 days') returning id into k1;
  insert into public.member_coupons(code, customer_id, source, title, expires_at) values ('BBBBBBBBBBBB', c2, 'manual', 'ของ B', now() + interval '10 days') returning id into k2;
  insert into t.ids values ('cpA', c1), ('cpK1', k1), ('cpK2', k2);

  a := t.svcj($q$select public.liff_present_coupon('Uaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1', 'AAAAAAAAAAAA')$q$);
  perform t.n('ออกรหัส 6 หลัก', (a->>'code' ~ '^[0-9]{6}$')::int, 1);

  perform t.login('cashier');
  r := public.pos_coupon_by_code(a->>'code');
  perform t.logout();
  perform t.s('รหัสชี้ไปคูปองและลูกค้าถูกใบ', (r->>'coupon_id') || ':' || (r->>'customer_id'), k1::text || ':' || c1::text);

  -- ขอรหัสใหม่: รหัสเก่าใช้ไม่ได้ทันที
  b := t.svcj($q$select public.liff_present_coupon('Uaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1', 'AAAAAAAAAAAA')$q$);
  perform t.n('รหัสใหม่ต่างจากเดิมเมื่อขอใหม่ (รหัสเดิมถูกแทน)', (select count(*) from public.coupon_presentations where coupon_id = k1), 1);
  insert into t.ids values ('cpOld', c1);
  create temp table cp_codes(old text, new text);
  insert into cp_codes values (a->>'code', b->>'code');
  grant all on cp_codes to public;
end $$;

select t.fails('รหัสเก่าหลังขอรหัสใหม่ใช้ไม่ได้', 'cashier',
  $q$select public.pos_coupon_by_code(case when (select old from cp_codes) = (select new from cp_codes) then 'x' else (select old from cp_codes) end)$q$, 'COUPON_CODE_INVALID');
select t.fails('รหัสมั่ว', 'cashier', $q$select public.pos_coupon_by_code('000000x')$q$, 'COUPON_CODE_INVALID');
select t.fails('ต้องเข้าสู่ระบบจึงใช้รหัสได้', 'postgres', $q$set local role anon; select public.pos_coupon_by_code('123456')$q$, 'permission denied');
select t.fails('ลูกค้าขอรหัสให้คูปองของคนอื่นไม่ได้', 'postgres', $q$set local role service_role; select public.liff_present_coupon('Uaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1', 'BBBBBBBBBBBB')$q$, 'COUPON_NOT_FOUND');
select t.fails('LINE ที่ไม่ใช่สมาชิก', 'postgres', $q$set local role service_role; select public.liff_present_coupon('Uzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz9', 'AAAAAAAAAAAA')$q$, 'MEMBER_NOT_FOUND');
select t.fails('พนักงาน/authenticated ออกรหัสแทนลูกค้าไม่ได้', 'cashier', $q$select public.liff_present_coupon('Uaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1', 'AAAAAAAAAAAA')$q$, 'permission denied');

-- หมดอายุ
do $$
declare a jsonb;
begin
  a := t.svcj($q$select public.liff_present_coupon('Uaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1', 'AAAAAAAAAAAA')$q$);
  update public.coupon_presentations set expires_at = now() - interval '1 second' where code = a->>'code';
  create temp table cp_exp(code text); insert into cp_exp values (a->>'code'); grant all on cp_exp to public;
end $$;
select t.fails('รหัสหมดอายุใช้ไม่ได้', 'cashier', $q$select public.pos_coupon_by_code((select code from cp_exp))$q$, 'COUPON_CODE_INVALID');

-- คูปองที่ใช้แล้ว/หมดอายุ ขอรหัสไม่ได้
do $$
begin
  update public.member_coupons set status = 'used', used_at = now() where id = t.id('cpK2');
end $$;
select t.fails('คูปองที่ใช้แล้วขอรหัสไม่ได้', 'postgres', $q$set local role service_role; select public.liff_present_coupon('Ubbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb2', 'BBBBBBBBBBBB')$q$, 'COUPON_NOT_USABLE');

-- รหัสที่ยังไม่หมดอายุแต่คูปองถูกใช้ไปแล้ว → ใช้ไม่ได้
do $$
declare a jsonb;
begin
  a := t.svcj($q$select public.liff_present_coupon('Uaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1', 'AAAAAAAAAAAA')$q$);
  update public.member_coupons set status = 'used', used_at = now() where id = t.id('cpK1');
  create temp table cp_used(code text); insert into cp_used values (a->>'code'); grant all on cp_used to public;
end $$;
select t.fails('คูปองถูกใช้ไปแล้ว รหัสที่ยังไม่หมดอายุก็ใช้ไม่ได้', 'cashier', $q$select public.pos_coupon_by_code((select code from cp_used))$q$, 'COUPON_ALREADY_USED');
