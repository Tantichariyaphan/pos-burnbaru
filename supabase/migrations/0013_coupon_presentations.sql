-- 0013: ลูกค้ากด "ใช้คูปอง" → ได้รหัส 6 หลักที่เปลี่ยนเอง (หมดอายุเร็ว) ให้พนักงานสแกน/พิมพ์ในหน้า POS
--  * รหัสผูกกับคูปองใบเดียว ออกใหม่ทุกครั้ง รหัสเก่าของคูปองนั้นใช้ไม่ได้ทันที แคปหน้าจอเก็บไว้ใช้ภายหลังไม่ได้
--  * รหัสเป็นแค่ "ตัวระบุคูปองชั่วคราว" — ไม่ตัดคูปอง การใช้คูปองจริงยังทำใน checkout_member_order เหมือนเดิม
--  * ลูกค้า (LIFF) เรียกผ่านเซิร์ฟเวอร์ด้วย service_role หลังตรวจ LINE ID token; พนักงานเรียก pos_coupon_by_code
begin;

create table public.coupon_presentations (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique check (code ~ '^[0-9]{6}$'),
  coupon_id   uuid not null references public.member_coupons(id) on delete cascade,
  expires_at  timestamptz not null,
  created_at  timestamptz not null default now()
);
create unique index coupon_presentations_coupon_uq on public.coupon_presentations(coupon_id);   -- หนึ่งคูปองมีรหัสที่ใช้งานได้ครั้งละหนึ่งรหัส
alter table public.coupon_presentations enable row level security;
revoke all on public.coupon_presentations from anon, authenticated;

create or replace function public.liff_present_coupon(p_line_user_id text, p_coupon_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_c uuid := public._customer_of_line(p_line_user_id);
  k public.member_coupons;
  v_code text;
  v_exp timestamptz := now() + interval '90 seconds';
  v_try integer := 0;
begin
  if v_c is null then
    raise exception 'MEMBER_NOT_FOUND';
  end if;
  select * into k from public.member_coupons where code = upper(btrim(coalesce(p_coupon_code, ''))) and customer_id = v_c for update;
  if not found then
    raise exception 'COUPON_NOT_FOUND';
  end if;
  if k.status <> 'unused' or k.expires_at <= now() then
    raise exception 'COUPON_NOT_USABLE';
  end if;

  delete from public.coupon_presentations where coupon_id = k.id or expires_at < now() - interval '1 hour';
  loop
    v_try := v_try + 1;
    v_code := lpad((floor(random() * 1000000))::int::text, 6, '0');
    begin
      insert into public.coupon_presentations(code, coupon_id, expires_at) values (v_code, k.id, v_exp);
      exit;
    exception when unique_violation then
      if v_try >= 8 then
        raise exception 'UNKNOWN_ERROR: code generation failed';
      end if;
    end;
  end loop;
  return jsonb_build_object('code', v_code, 'expires_at', v_exp, 'title', k.title);
end $$;

-- พนักงาน: รหัสจากลูกค้า → คูปอง + สมาชิก (ไม่ตัดคูปอง)
create or replace function public.pos_coupon_by_code(p_code text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  p public.coupon_presentations;
  k public.member_coupons;
begin
  perform public.require_role(null);
  select * into p from public.coupon_presentations where code = btrim(coalesce(p_code, ''));
  if not found or p.expires_at <= now() then
    raise exception 'COUPON_CODE_INVALID';
  end if;
  select * into k from public.member_coupons where id = p.coupon_id;
  if k.status <> 'unused' then
    raise exception 'COUPON_ALREADY_USED';
  end if;
  if k.expires_at <= now() then
    raise exception 'COUPON_EXPIRED';
  end if;
  if not exists (select 1 from public.customers where id = k.customer_id and active) then
    raise exception 'MEMBER_NOT_FOUND';
  end if;
  return jsonb_build_object('customer_id', k.customer_id, 'coupon_id', k.id, 'title', k.title);
end $$;

grant execute on function public.liff_present_coupon(text, text) to service_role;
grant execute on function public.pos_coupon_by_code(text) to authenticated;
revoke execute on function public.liff_present_coupon(text, text), public.pos_coupon_by_code(text) from public, anon;
revoke execute on function public.liff_present_coupon(text, text) from authenticated;

commit;
