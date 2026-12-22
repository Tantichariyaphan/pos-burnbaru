-- 0014: เจ้าของเพิ่มแสตมป์ถึงเกณฑ์ → ได้คูปองรางวัลทันที (รันต่อจาก financial + membership)
do $$
declare c uuid; v_per integer; v_before integer; v_k integer;
begin
  update public.loyalty_settings set membership_enabled = true, stamps_enabled = true;
  select stamps_per_reward into v_per from public.loyalty_settings;
  insert into public.customers(name, phone) values ('ลูกค้าแสตมป์', '0899990014') returning id into c;
  insert into public.member_profiles(customer_id, member_no, joined_via) values (c, 'BB-T0014', 'pos');
  insert into t.ids values ('stC', c);

  perform t.as('mgr', format($q$select public.member_adjust_points(%L,'stamps',%s,'ทดสอบ','st-a')$q$, c, v_per + 1));
  perform t.n('เพิ่มแสตมป์ถึงเกณฑ์ → ได้คูปองรางวัล 1 ใบ', (select count(*) from public.member_coupons where customer_id = c and source = 'reward'), 1);
  perform t.n('แสตมป์คงเหลือ = เกินเกณฑ์ 1 ดวง', (select stamps_balance from public.member_profiles where customer_id = c), 1);

  perform t.as('mgr', format($q$select public.member_adjust_points(%L,'stamps',%s,'ทดสอบ','st-a')$q$, c, v_per + 1));
  perform t.n('ปรับซ้ำ key เดิมไม่ออกคูปองซ้ำ', (select count(*) from public.member_coupons where customer_id = c and source = 'reward'), 1);

  perform t.as('mgr', format($q$select public.member_adjust_points(%L,'stamps',%s,'ทดสอบ','st-b')$q$, c, v_per * 2));
  perform t.n('ข้ามเกณฑ์หลายครั้งได้หลายใบ', (select count(*) from public.member_coupons where customer_id = c and source = 'reward'), 3);

  perform t.as('mgr', format($q$select public.member_adjust_points(%L,'stamps',1,'ทดสอบ','st-c')$q$, c));
  perform t.n('ยังไม่ถึงเกณฑ์ไม่ออกคูปองเพิ่ม', (select count(*) from public.member_coupons where customer_id = c and source = 'reward'), 3);
end $$;
select t.fails('แคชเชียร์เรียกฟังก์ชันแลกแสตมป์ภายในไม่ได้', 'cashier', $q$select public._convert_stamps_to_rewards(gen_random_uuid(), 'x')$q$, 'permission denied');
