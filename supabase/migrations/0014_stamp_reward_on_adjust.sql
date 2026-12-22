-- 0014: เจ้าของ/ผู้จัดการเพิ่มแสตมป์ให้สมาชิกแล้วถึงเกณฑ์ → แลกเป็นคูปองรางวัลทันที (เดิมแลกเฉพาะตอนมีบิลซื้อ จึงค้าง เช่น 13/12)
--  * ใช้กติกาเดียวกับตอนซื้อ: ตัดแสตมป์ stamps_per_reward ต่อคูปอง 1 ใบ, วนได้หลายใบ, มี idempotency key
--  * ปรับยอดซ้ำด้วย key เดิม (duplicate) จะไม่ออกคูปองซ้ำ
--  * ท้ายไฟล์: แลกย้อนหลังให้สมาชิกที่แสตมป์ถึงเกณฑ์ค้างอยู่แล้ว
begin;

create or replace function public._convert_stamps_to_rewards(p_customer uuid, p_key text) returns integer
language plpgsql security definer set search_path = public as $$
declare
  v_set public.loyalty_settings;
  v_prof public.member_profiles;
  v_led uuid;
  v_i integer := 0;
begin
  select * into v_set from public.loyalty_settings;
  if not v_set.membership_enabled or not v_set.stamps_enabled then
    return 0;
  end if;
  loop
    select * into v_prof from public.member_profiles where customer_id = p_customer for update;
    exit when not found or v_prof.stamps_balance < v_set.stamps_per_reward;
    v_i := v_i + 1;
    v_led := public._ledger_post(p_customer, 'stamps', 'REDEEM', -v_set.stamps_per_reward,
                                 p_key || ':reward:' || v_i, null, null, 'stamp reward');
    exit when v_led is null;
    perform public._issue_coupon(p_customer, null, 'reward', v_set.stamp_reward_title,
                                 'ได้รับจากการสะสมแสตมป์ครบ ' || v_set.stamps_per_reward || ' ดวง', null,
                                 now() + make_interval(days => v_set.stamp_reward_expire_days),
                                 'stamp-reward:' || v_led::text);
  end loop;
  return v_i;
end $$;
revoke execute on function public._convert_stamps_to_rewards(uuid, text) from public, anon, authenticated;

create or replace function public.member_adjust_points(p_customer uuid, p_currency text, p_amount integer, p_reason text, p_key text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_emp uuid; v_id uuid;
begin
  v_emp := public.require_role(array['owner','manager']);
  if p_currency not in ('points','stamps') then raise exception 'INVALID_INPUT: currency'; end if;
  if p_amount is null or p_amount = 0 or abs(p_amount) > 100000 then raise exception 'INVALID_AMOUNT'; end if;
  if p_reason is null or length(btrim(p_reason)) = 0 then raise exception 'REASON_REQUIRED'; end if;
  if p_key is null or length(btrim(p_key)) = 0 then raise exception 'INVALID_INPUT: key'; end if;
  v_id := public._ledger_post(p_customer, p_currency, 'ADMIN_ADJUSTMENT', p_amount, 'adjust:' || p_key,
                              null, null, btrim(p_reason), v_emp);
  if v_id is not null and p_currency = 'stamps' and p_amount > 0 then
    perform public._convert_stamps_to_rewards(p_customer, 'adjust:' || p_key);
  end if;
  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'member_adjust', 'member_profiles', p_customer::text,
          jsonb_build_object('currency', p_currency, 'amount', p_amount, 'reason', btrim(p_reason), 'duplicate', v_id is null));
  return public._member_card(p_customer);
end $$;

-- แลกย้อนหลัง: สมาชิกที่แสตมป์ถึงเกณฑ์แล้วแต่ยังค้าง (เช่น เจ้าของเพิ่มแสตมป์ให้ก่อนอัปเดตนี้)
do $$
declare r record;
begin
  for r in
    select p.customer_id from public.member_profiles p, public.loyalty_settings s
     where s.membership_enabled and s.stamps_enabled and p.stamps_balance >= s.stamps_per_reward
  loop
    perform public._convert_stamps_to_rewards(r.customer_id, 'backfill0014:' || r.customer_id::text);
  end loop;
end $$;

commit;
