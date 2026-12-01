-- =====================================================================
-- 0006: หลายสาขา + มาตรการกันทุจริตการเงิน
--
-- หลักการ
--  * เพิ่มอย่างเดียว: ข้อมูลเดิมทั้งหมดเข้า "สาขาหลัก" (MAIN) ด้วย default ของคอลัมน์ใหม่
--    (PostgreSQL ไม่เขียนแถวเดิมซ้ำ) → ไม่แก้ยอด/ประวัติการเงินย้อนหลัง
--  * แยกตามสาขา: ออเดอร์ (เลขที่ออเดอร์), กะ/ลิ้นชักเงินสด, เงินเข้า-ออก, คืนเงิน, สต็อก
--  * ใช้ร่วมกัน: เมนู/ราคา/ส่วนลด/สมาชิก/คิว-งานผลิต (คิวยังไม่แยกสาขา — ดู docs/BRANCHES.md)
--  * เจ้าของ (owner) เห็นและทำได้ทุกสาขา; ผู้จัดการ/แคชเชียร์ผูกสาขาเดียว
--  * การเขียนข้อมูลการเงินยังผ่านฟังก์ชัน SECURITY DEFINER เท่านั้น (เช่นเดิม)
-- =====================================================================
begin;

-- ---------- branches ----------
create table public.branches (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique check (code ~ '^[A-Z0-9_-]{2,20}$'),
  name        text not null unique check (length(btrim(name)) > 0 and length(name) <= 100),
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create trigger branches_touch before update on public.branches
  for each row execute function public.touch_updated_at();
create trigger audit_branches after insert or update on public.branches
  for each row execute function public.audit_row();

insert into public.branches (id, code, name)
values ('b0000000-0000-4000-8000-000000000001', 'MAIN', 'สาขาหลัก');

-- ---------- employees: ผูกสาขา ----------
alter table public.employees add column branch_id uuid references public.branches(id) on delete restrict;
update public.employees set branch_id = 'b0000000-0000-4000-8000-000000000001' where role <> 'owner';
-- เจ้าของไม่ผูกสาขา (เห็นทุกสาขา); ผู้จัดการ/แคชเชียร์ที่ใช้งานอยู่ต้องมีสาขา
alter table public.employees add constraint employees_branch_chk
  check (role = 'owner' or branch_id is not null or not active);

-- ---------- helper: สิทธิ์ตามสาขา ----------
create or replace function public.auth_branch_id() returns uuid
language sql stable security definer set search_path = public as $$
  select branch_id from public.employees where id = auth.uid() and active
$$;

create or replace function public.can_access_branch(p_branch uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select e.role = 'owner' or e.branch_id = p_branch
       from public.employees e where e.id = auth.uid() and e.active), false)
$$;

create or replace function public._assert_branch(p_branch uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.can_access_branch(p_branch) then
    raise exception 'FORBIDDEN_BRANCH';
  end if;
end $$;

-- ---------- คอลัมน์ branch_id ของตารางที่แยกตามสาขา ----------
-- default คงที่ = สาขาหลัก (ไม่เขียนแถวเดิมซ้ำ) แล้วถอด default ออกเพื่อให้การเขียนใหม่ต้องระบุสาขาเสมอ
alter table public.registers       add column branch_id uuid not null default 'b0000000-0000-4000-8000-000000000001' references public.branches(id) on delete restrict;
alter table public.shifts          add column branch_id uuid not null default 'b0000000-0000-4000-8000-000000000001' references public.branches(id) on delete restrict;
alter table public.orders          add column branch_id uuid not null default 'b0000000-0000-4000-8000-000000000001' references public.branches(id) on delete restrict;
alter table public.refunds         add column branch_id uuid not null default 'b0000000-0000-4000-8000-000000000001' references public.branches(id) on delete restrict;
alter table public.cash_movements  add column branch_id uuid not null default 'b0000000-0000-4000-8000-000000000001' references public.branches(id) on delete restrict;
alter table public.inventory_items add column branch_id uuid not null default 'b0000000-0000-4000-8000-000000000001' references public.branches(id) on delete restrict;
alter table public.order_counters  add column branch_id uuid not null default 'b0000000-0000-4000-8000-000000000001' references public.branches(id) on delete restrict;

alter table public.registers       alter column branch_id drop default;
alter table public.shifts          alter column branch_id drop default;
alter table public.orders          alter column branch_id drop default;
alter table public.refunds         alter column branch_id drop default;
alter table public.cash_movements  alter column branch_id drop default;
alter table public.inventory_items alter column branch_id drop default;
alter table public.order_counters  alter column branch_id drop default;

-- เลขที่ออเดอร์นับแยกตามสาขา/วัน
alter table public.order_counters drop constraint order_counters_pkey;
alter table public.order_counters add primary key (branch_id, business_date);
alter table public.orders drop constraint orders_business_date_order_no_key;
alter table public.orders add constraint orders_branch_date_no_key unique (branch_id, business_date, order_no);
-- ชื่อวัตถุดิบซ้ำได้ข้ามสาขา
alter table public.inventory_items drop constraint inventory_items_name_key;
alter table public.inventory_items add constraint inventory_items_branch_name_key unique (branch_id, name);

create index shifts_branch_idx          on public.shifts(branch_id, opened_at desc);
create index orders_branch_idx          on public.orders(branch_id, business_date, created_at desc);
create index refunds_branch_idx         on public.refunds(branch_id, created_at desc);
create index cash_movements_branch_idx  on public.cash_movements(branch_id, created_at desc);

-- ---------- ความสอดคล้องของสาขา (ป้องกันซ้ำอีกชั้นนอกเหนือจากฟังก์ชัน) ----------
create or replace function public.shifts_branch_check() returns trigger
language plpgsql as $$
begin
  if not exists (select 1 from public.registers r where r.id = new.register_id and r.branch_id = new.branch_id) then
    raise exception 'BRANCH_MISMATCH: shift/register';
  end if;
  return new;
end $$;
create trigger shifts_branch_check_trg before insert on public.shifts
  for each row execute function public.shifts_branch_check();

create or replace function public.orders_branch_check() returns trigger
language plpgsql as $$
begin
  if not exists (select 1 from public.shifts s where s.id = new.shift_id and s.branch_id = new.branch_id) then
    raise exception 'BRANCH_MISMATCH: order/shift';
  end if;
  return new;
end $$;
create trigger orders_branch_check_trg before insert on public.orders
  for each row execute function public.orders_branch_check();

create or replace function public.refunds_branch_check() returns trigger
language plpgsql as $$
begin
  if not exists (select 1 from public.orders o where o.id = new.order_id and o.branch_id = new.branch_id) then
    raise exception 'BRANCH_MISMATCH: refund/order';
  end if;
  if new.shift_id is not null
     and not exists (select 1 from public.shifts s where s.id = new.shift_id and s.branch_id = new.branch_id) then
    raise exception 'BRANCH_MISMATCH: refund/shift';
  end if;
  return new;
end $$;
create trigger refunds_branch_check_trg before insert on public.refunds
  for each row execute function public.refunds_branch_check();

create or replace function public.cash_movements_branch_check() returns trigger
language plpgsql as $$
begin
  if new.shift_id is not null
     and not exists (select 1 from public.shifts s where s.id = new.shift_id and s.branch_id = new.branch_id) then
    raise exception 'BRANCH_MISMATCH: cash movement/shift';
  end if;
  return new;
end $$;
create trigger cash_movements_branch_check_trg before insert on public.cash_movements
  for each row execute function public.cash_movements_branch_check();

-- สาขาของออเดอร์/กะห้ามเปลี่ยน (guard เดิม + branch_id)
create or replace function public.orders_guard() returns trigger
language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'IMMUTABLE_RECORD: DELETE on orders is not allowed';
  end if;
  if (new.id, new.order_no, new.business_date, new.shift_id, new.employee_id, new.customer_id,
      new.subtotal_satang, new.discount_id, new.discount_name, new.discount_satang,
      new.total_satang, new.created_at, new.branch_id)
     is distinct from
     (old.id, old.order_no, old.business_date, old.shift_id, old.employee_id, old.customer_id,
      old.subtotal_satang, old.discount_id, old.discount_name, old.discount_satang,
      old.total_satang, old.created_at, old.branch_id)
  then
    raise exception 'IMMUTABLE_RECORD: financial columns of orders cannot be changed';
  end if;
  return new;
end $$;

create or replace function public.shifts_guard() returns trigger
language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'IMMUTABLE_RECORD: DELETE on shifts is not allowed';
  end if;
  if old.status = 'closed' then
    raise exception 'IMMUTABLE_RECORD: a closed shift cannot be modified';
  end if;
  if (new.id, new.register_id, new.opened_by, new.opened_at, new.opening_cash_satang, new.branch_id)
     is distinct from
     (old.id, old.register_id, old.opened_by, old.opened_at, old.opening_cash_satang, old.branch_id)
  then
    raise exception 'IMMUTABLE_RECORD: opening data of a shift cannot be changed';
  end if;
  return new;
end $$;

-- ย้ายสาขาพนักงานไม่ได้ขณะมีกะเปิดอยู่
create or replace function public.employees_branch_guard() returns trigger
language plpgsql as $$
begin
  if new.branch_id is distinct from old.branch_id
     and exists (select 1 from public.shifts s where s.opened_by = old.id and s.status = 'open') then
    raise exception 'EMPLOYEE_HAS_OPEN_SHIFT';
  end if;
  return new;
end $$;
create trigger employees_branch_guard_trg before update on public.employees
  for each row execute function public.employees_branch_guard();

-- ---------- ตั้งค่า/ส่วนลดสำหรับมาตรการกันทุจริต ----------
-- ผลต่างเงินสดตอนปิดกะที่เกินค่านี้ (สตางค์) จะเข้าคิว "รอผู้จัดการ/เจ้าของตรวจสอบ" (0 = ทุกครั้งที่ไม่ตรง)
alter table public.settings add column variance_tolerance_satang integer not null default 0
  check (variance_tolerance_satang >= 0 and variance_tolerance_satang <= 100000);
-- ผู้จัดการคืนเงินเกินวงเงินนี้ได้เฉพาะเจ้าของ (NULL = ไม่จำกัด เหมือนเดิม)
alter table public.settings add column manager_refund_limit_satang integer
  check (manager_refund_limit_satang is null or manager_refund_limit_satang > 0);
-- ส่วนลดที่ต้องมีเหตุผล/รหัสอนุมัติจากผู้จัดการ (ค่าเริ่มต้น = ไม่ต้อง เหมือนเดิม)
alter table public.discounts add column requires_approval boolean not null default false;

-- ---------- รหัสอนุมัติส่วนลด (ใช้ได้ครั้งเดียว หมดอายุเอง) ----------
create table public.approval_codes (
  id             uuid primary key default gen_random_uuid(),
  branch_id      uuid not null references public.branches(id) on delete restrict,
  discount_id    uuid not null references public.discounts(id) on delete restrict,
  code_hash      text not null check (code_hash ~ '^[0-9a-f]{64}$'),
  reason         text not null check (length(btrim(reason)) > 0),
  created_by     uuid not null references public.employees(id) on delete restrict,
  created_at     timestamptz not null default now(),
  expires_at     timestamptz not null,
  used_at        timestamptz,
  used_by        uuid references public.employees(id) on delete restrict,
  used_order_id  uuid unique references public.orders(id) on delete restrict,
  check ((used_at is null) = (used_by is null) and (used_at is null) = (used_order_id is null))
);
create unique index approval_codes_live_idx on public.approval_codes(branch_id, code_hash) where used_at is null;
create index approval_codes_branch_idx on public.approval_codes(branch_id, created_at desc);

-- ---------- ตรวจผลต่างเงินสดตอนปิดกะ ----------
create table public.shift_reviews (
  shift_id        uuid primary key references public.shifts(id) on delete restrict,
  branch_id       uuid not null references public.branches(id) on delete restrict,
  variance_satang integer not null check (variance_satang <> 0),
  status          text not null default 'pending' check (status in ('pending','reviewed')),
  reviewed_by     uuid references public.employees(id) on delete restrict,
  reviewed_at     timestamptz,
  note            text,
  created_at      timestamptz not null default now(),
  check ((status = 'pending' and reviewed_by is null and reviewed_at is null and note is null)
      or (status = 'reviewed' and reviewed_by is not null and reviewed_at is not null
          and note is not null and length(btrim(note)) > 0))
);
create index shift_reviews_branch_idx on public.shift_reviews(branch_id, status, created_at desc);

create or replace function public.shift_reviews_guard() returns trigger
language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'IMMUTABLE_RECORD: DELETE on shift_reviews is not allowed';
  end if;
  if old.status = 'reviewed' then
    raise exception 'IMMUTABLE_RECORD: a reviewed shift variance cannot be modified';
  end if;
  if (new.shift_id, new.branch_id, new.variance_satang, new.created_at)
     is distinct from (old.shift_id, old.branch_id, old.variance_satang, old.created_at) then
    raise exception 'IMMUTABLE_RECORD: variance of a review cannot be changed';
  end if;
  return new;
end $$;
create trigger shift_reviews_guard_trg before update or delete on public.shift_reviews
  for each row execute function public.shift_reviews_guard();

-- =====================================================================
-- handle_new_user: ใส่สาขาให้พนักงานที่เจ้าของสร้าง (app_metadata.pos_branch)
-- =====================================================================
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_role text;
  v_active boolean;
  v_name text;
  v_branch uuid;
begin
  v_name := coalesce(nullif(btrim(new.raw_app_meta_data->>'pos_name'), ''),
                     nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
                     'พนักงาน');
  if not exists (select 1 from public.employees) then
    v_role := 'owner'; v_active := true;
  elsif (new.raw_app_meta_data->>'pos_role') in ('owner','manager','cashier') then
    v_role := new.raw_app_meta_data->>'pos_role'; v_active := true;
  else
    v_role := 'cashier'; v_active := false;
  end if;

  if v_role <> 'owner' and v_active then
    begin
      v_branch := nullif(new.raw_app_meta_data->>'pos_branch', '')::uuid;
    exception when invalid_text_representation then
      v_branch := null;
    end;
    if v_branch is null or not exists (select 1 from public.branches b where b.id = v_branch and b.active) then
      raise exception 'BRANCH_REQUIRED';
    end if;
  end if;

  insert into public.employees(id, name, email, role, active, branch_id)
  values (new.id, v_name, new.email, v_role, v_active, v_branch);
  return new;
end $$;

-- =====================================================================
-- เลือกกะที่เปิดอยู่ (เฉพาะสาขาที่ผู้เรียกเข้าถึงได้)
-- =====================================================================
create or replace function public.resolve_open_shift(p_shift_id uuid, p_lock text default 'none')
returns public.shifts
language plpgsql security definer set search_path = public as $$
declare
  v_shift public.shifts;
  v_count integer;
begin
  if p_shift_id is not null then
    if p_lock = 'update' then
      select * into v_shift from public.shifts where id = p_shift_id and status = 'open' for update;
    elsif p_lock = 'share' then
      select * into v_shift from public.shifts where id = p_shift_id and status = 'open' for share;
    else
      select * into v_shift from public.shifts where id = p_shift_id and status = 'open';
    end if;
    if not found or not public.can_access_branch(v_shift.branch_id) then
      raise exception 'SHIFT_NOT_OPEN';
    end if;
    return v_shift;
  end if;

  select count(*) into v_count from public.shifts s
   where s.status = 'open' and public.can_access_branch(s.branch_id);
  if v_count = 0 then
    return null;
  elsif v_count > 1 then
    raise exception 'SHIFT_REQUIRED';
  end if;
  if p_lock = 'update' then
    select * into v_shift from public.shifts s where s.status = 'open' and public.can_access_branch(s.branch_id) for update;
  elsif p_lock = 'share' then
    select * into v_shift from public.shifts s where s.status = 'open' and public.can_access_branch(s.branch_id) for share;
  else
    select * into v_shift from public.shifts s where s.status = 'open' and public.can_access_branch(s.branch_id);
  end if;
  return v_shift;
end $$;

-- =====================================================================
-- จัดการสาขา (เจ้าของเท่านั้น)
-- =====================================================================
create or replace function public.create_branch(p_code text, p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_id uuid;
  v_code text := upper(btrim(coalesce(p_code, '')));
  v_name text := btrim(coalesce(p_name, ''));
begin
  v_emp := public.require_role(array['owner']);
  if v_code !~ '^[A-Z0-9_-]{2,20}$' then
    raise exception 'INVALID_INPUT: code';
  end if;
  if length(v_name) = 0 or length(v_name) > 100 then
    raise exception 'INVALID_INPUT: name';
  end if;
  begin
    insert into public.branches(code, name) values (v_code, v_name) returning id into v_id;
  exception when unique_violation then
    raise exception 'BRANCH_EXISTS';
  end;
  -- เครื่อง POS/ลิ้นชักเงินสดเครื่องแรกของสาขา
  insert into public.registers(name, branch_id) values ('POS 1 · ' || v_name, v_id);
  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'create_branch', 'branches', v_id::text, jsonb_build_object('code', v_code, 'name', v_name));
  return v_id;
end $$;

create or replace function public.set_branch_active(p_branch uuid, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
begin
  v_emp := public.require_role(array['owner']);
  if p_branch = 'b0000000-0000-4000-8000-000000000001' and not p_active then
    raise exception 'MAIN_BRANCH_REQUIRED';
  end if;
  if not p_active and exists (select 1 from public.shifts where branch_id = p_branch and status = 'open') then
    raise exception 'BRANCH_HAS_OPEN_SHIFT';
  end if;
  if not p_active and exists (select 1 from public.employees where branch_id = p_branch and active) then
    raise exception 'BRANCH_HAS_STAFF';
  end if;
  update public.branches set active = p_active where id = p_branch;
  if not found then
    raise exception 'BRANCH_NOT_FOUND';
  end if;
  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'set_branch_active', 'branches', p_branch::text, jsonb_build_object('active', p_active));
end $$;

-- =====================================================================
-- เปิดกะ / ปิดกะ / สรุปกะ
-- =====================================================================
create or replace function public.open_shift(p_register_id uuid, p_opening_cash_satang integer)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_id uuid;
  v_reg public.registers;
begin
  v_emp := public.require_role(null);
  if p_opening_cash_satang is null or p_opening_cash_satang < 0 or p_opening_cash_satang > 1000000000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  select * into v_reg from public.registers where id = p_register_id and active;
  if not found then
    raise exception 'REGISTER_NOT_FOUND';
  end if;
  if not exists (select 1 from public.branches where id = v_reg.branch_id and active) then
    raise exception 'BRANCH_INACTIVE';
  end if;
  perform public._assert_branch(v_reg.branch_id);

  begin
    insert into public.shifts(register_id, opened_by, opening_cash_satang, branch_id)
    values (p_register_id, v_emp, p_opening_cash_satang, v_reg.branch_id)
    returning id into v_id;
  exception when unique_violation then
    raise exception 'SHIFT_ALREADY_OPEN';
  end;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'open_shift', 'shifts', v_id::text,
          jsonb_build_object('opening_cash_satang', p_opening_cash_satang, 'branch_id', v_reg.branch_id));
  return v_id;
end $$;

-- แคชเชียร์ไม่เห็นยอดเงินสดที่ระบบคาดไว้ (ปิดกะแบบนับเงินปิดตา)
create or replace function public._redact_cash(p_sum jsonb) returns jsonb
language sql immutable as $$
  select p_sum - array['expected_cash_satang','variance_satang','cash_sales_satang','cash_refunds_satang',
                       'cash_in_satang','cash_out_satang','cash_payments_satang','cash_order_count']
$$;

create or replace function public.close_shift(
  p_shift_id uuid, p_counted_cash_satang integer, p_note text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_shift public.shifts;
  v_sum jsonb;
  v_expected integer;
  v_variance integer;
  v_tol integer;
  v_needs_review boolean;
begin
  v_emp := public.require_role(null);
  if p_counted_cash_satang is null or p_counted_cash_satang < 0 or p_counted_cash_satang > 1000000000 then
    raise exception 'INVALID_AMOUNT';
  end if;

  select * into v_shift from public.shifts where id = p_shift_id and status = 'open' for update;
  if not found then
    raise exception 'SHIFT_NOT_OPEN';
  end if;
  perform public._assert_branch(v_shift.branch_id);

  v_sum := public.compute_shift_summary(p_shift_id);
  v_expected := (v_sum->>'expected_cash_satang')::integer;
  v_variance := p_counted_cash_satang - v_expected;
  v_sum := v_sum || jsonb_build_object(
    'counted_cash_satang', p_counted_cash_satang,
    'variance_satang', v_variance
  );

  update public.shifts
     set status = 'closed', closed_by = v_emp, closed_at = now(),
         counted_cash_satang = p_counted_cash_satang,
         expected_cash_satang = v_expected,
         variance_satang = v_variance,
         summary = v_sum,
         close_note = nullif(btrim(coalesce(p_note, '')), '')
   where id = p_shift_id;

  select variance_tolerance_satang into v_tol from public.settings;
  v_needs_review := v_variance <> 0 and abs(v_variance) > coalesce(v_tol, 0);
  if v_needs_review then
    insert into public.shift_reviews(shift_id, branch_id, variance_satang)
    values (p_shift_id, v_shift.branch_id, v_variance);
  end if;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'close_shift', 'shifts', p_shift_id::text,
          v_sum || jsonb_build_object('branch_id', v_shift.branch_id, 'needs_review', v_needs_review));

  if public.auth_role() = 'cashier' then
    return public._redact_cash(v_sum) || jsonb_build_object('needs_review', v_needs_review);
  end if;
  return v_sum || jsonb_build_object('needs_review', v_needs_review);
end $$;

create or replace function public.get_shift_summary(p_shift_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_shift public.shifts;
  v_role text;
  v_sum jsonb;
begin
  perform public.require_role(null);
  v_role := public.auth_role();
  select * into v_shift from public.shifts where id = p_shift_id;
  if not found then
    raise exception 'SHIFT_NOT_FOUND';
  end if;
  perform public._assert_branch(v_shift.branch_id);
  if v_shift.status = 'closed' then
    if v_role = 'cashier' and (v_shift.opened_at at time zone 'Asia/Bangkok')::date <> public.bkk_today() then
      raise exception 'FORBIDDEN';
    end if;
    v_sum := v_shift.summary;
  else
    v_sum := public.compute_shift_summary(p_shift_id);
  end if;
  if v_role = 'cashier' then
    return public._redact_cash(v_sum);
  end if;
  return v_sum;
end $$;

-- ผู้จัดการ/เจ้าของตรวจผลต่างเงินสด (ต้องไม่ใช่คนปิดกะเดียวกัน ยกเว้นเจ้าของ)
create or replace function public.review_shift_variance(p_shift_id uuid, p_note text) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  r public.shift_reviews;
  v_closer uuid;
begin
  v_emp := public.require_role(array['owner','manager']);
  if p_note is null or length(btrim(p_note)) = 0 then
    raise exception 'REASON_REQUIRED';
  end if;
  select * into r from public.shift_reviews where shift_id = p_shift_id for update;
  if not found then
    raise exception 'REVIEW_NOT_FOUND';
  end if;
  perform public._assert_branch(r.branch_id);
  if r.status = 'reviewed' then
    raise exception 'ALREADY_REVIEWED';
  end if;
  select closed_by into v_closer from public.shifts where id = p_shift_id;
  if v_closer = v_emp and public.auth_role() <> 'owner' then
    raise exception 'SELF_REVIEW_NOT_ALLOWED';
  end if;
  update public.shift_reviews
     set status = 'reviewed', reviewed_by = v_emp, reviewed_at = now(), note = btrim(p_note)
   where shift_id = p_shift_id;
  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'review_shift_variance', 'shifts', p_shift_id::text,
          jsonb_build_object('variance_satang', r.variance_satang, 'note', btrim(p_note)));
end $$;

-- =====================================================================
-- รหัสอนุมัติส่วนลด
-- =====================================================================
create or replace function public.create_discount_approval(
  p_discount_id uuid, p_reason text, p_branch_id uuid default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_branch uuid;
  v_code text;
  v_exp timestamptz := now() + interval '10 minutes';
  v_id uuid;
  v_try integer := 0;
begin
  v_emp := public.require_role(array['owner','manager']);
  if p_reason is null or length(btrim(p_reason)) = 0 then
    raise exception 'REASON_REQUIRED';
  end if;
  if not exists (select 1 from public.discounts where id = p_discount_id and active) then
    raise exception 'DISCOUNT_INVALID';
  end if;
  v_branch := coalesce(p_branch_id, public.auth_branch_id());
  if v_branch is null then
    raise exception 'BRANCH_REQUIRED';
  end if;
  perform public._assert_branch(v_branch);
  if not exists (select 1 from public.branches where id = v_branch and active) then
    raise exception 'BRANCH_INACTIVE';
  end if;

  loop
    v_try := v_try + 1;
    v_code := lpad((('x' || substr(encode(sha256(convert_to(gen_random_uuid()::text, 'utf8')), 'hex'), 1, 7))::bit(28)::integer % 1000000)::text, 6, '0');
    begin
      insert into public.approval_codes(branch_id, discount_id, code_hash, reason, created_by, expires_at)
      values (v_branch, p_discount_id, encode(sha256(convert_to(v_code, 'utf8')), 'hex'), btrim(p_reason), v_emp, v_exp)
      returning id into v_id;
      exit;
    exception when unique_violation then
      if v_try >= 5 then raise exception 'UNKNOWN_ERROR'; end if;
    end;
  end loop;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'discount_approval_created', 'approval_codes', v_id::text,
          jsonb_build_object('discount_id', p_discount_id, 'branch_id', v_branch, 'reason', btrim(p_reason)));
  return jsonb_build_object('code', v_code, 'expires_at', v_exp, 'approval_id', v_id);
end $$;

-- =====================================================================
-- ชำระเงิน: เลขที่ออเดอร์ต่อสาขา, สต็อกต่อสาขา, ส่วนลดที่ต้องอนุมัติ
-- =====================================================================
drop function public.checkout_order(uuid, uuid, jsonb, uuid, text, integer, text, uuid, text);
create or replace function public.checkout_order(
  p_idempotency_key uuid,
  p_shift_id uuid,
  p_items jsonb,
  p_discount_id uuid,
  p_method text,
  p_received_satang integer,
  p_reference text default null,
  p_customer_id uuid default null,
  p_note text default null,
  p_approval_code text default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_role text;
  v_settings public.settings;
  v_shift public.shifts;
  v_existing uuid;
  v_item jsonb;
  v_prod public.products;
  v_cat_name text;
  v_qty integer;
  v_addon_ids uuid[];
  v_addon_id uuid;
  v_addon public.addons;
  v_addons_json jsonb;
  v_addon_unit integer;
  v_line bigint;
  v_lines jsonb := '[]'::jsonb;
  v_subtotal bigint := 0;
  v_discount public.discounts;
  v_disc integer := 0;
  v_total integer;
  v_change integer;
  v_order_id uuid := gen_random_uuid();
  v_order_item_id uuid;
  v_no integer;
  v_bdate date := public.bkk_today();
  v_line_rec jsonb;
  v_recipe record;
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_appr public.approval_codes;
  v_use_appr boolean := false;
begin
  v_emp := public.require_role(null);
  v_role := public.auth_role();

  if p_idempotency_key is null then
    raise exception 'INVALID_INPUT: idempotency key is required';
  end if;

  select order_id into v_existing from public.payments where idempotency_key = p_idempotency_key;
  if found then
    return v_existing;
  end if;

  select * into v_settings from public.settings;
  if not v_settings.sales_enabled then
    raise exception 'SALES_DISABLED';
  end if;

  v_shift := public.resolve_open_shift(p_shift_id, 'share');
  if v_shift.id is null then
    raise exception 'SHIFT_NOT_OPEN';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'EMPTY_ORDER';
  end if;
  if jsonb_array_length(p_items) > 100 then
    raise exception 'INVALID_INPUT: too many lines';
  end if;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    if v_qty is null or v_qty < 1 or v_qty > 99 then
      raise exception 'INVALID_QUANTITY';
    end if;

    select * into v_prod from public.products where id = (v_item->>'product_id')::uuid;
    if not found or not v_prod.is_active then
      raise exception 'PRODUCT_UNAVAILABLE';
    end if;
    if not v_prod.is_available then
      raise exception 'PRODUCT_SOLD_OUT: %', v_prod.name;
    end if;
    if v_prod.price_satang is null then
      raise exception 'PRICE_NOT_SET: %', v_prod.name;
    end if;
    select c.name into v_cat_name from public.categories c where c.id = v_prod.category_id;

    v_addon_ids := array(
      select distinct x::uuid
      from jsonb_array_elements_text(coalesce(v_item->'addon_ids', '[]'::jsonb)) as t(x)
    );
    v_addons_json := '[]'::jsonb;
    v_addon_unit := 0;
    foreach v_addon_id in array v_addon_ids loop
      select a.* into v_addon
        from public.addons a
        join public.product_addons pa on pa.addon_id = a.id and pa.product_id = v_prod.id
       where a.id = v_addon_id and a.active;
      if not found then
        raise exception 'ADDON_INVALID';
      end if;
      v_addons_json := v_addons_json || jsonb_build_object(
        'id', v_addon.id, 'name', v_addon.name, 'price_satang', v_addon.price_satang);
      v_addon_unit := v_addon_unit + v_addon.price_satang;
    end loop;

    v_line := (v_prod.price_satang::bigint + v_addon_unit) * v_qty;
    v_subtotal := v_subtotal + v_line;
    if v_subtotal > 100000000 then
      raise exception 'AMOUNT_TOO_LARGE';
    end if;

    v_lines := v_lines || jsonb_build_object(
      'product_id', v_prod.id, 'product_name', v_prod.name, 'category_name', v_cat_name,
      'unit_price_satang', v_prod.price_satang, 'addons', v_addons_json,
      'addon_unit_satang', v_addon_unit, 'quantity', v_qty, 'line_total_satang', v_line);
  end loop;

  -- ----- ส่วนลด (+ เหตุผล/รหัสอนุมัติสำหรับส่วนลดที่ตั้งว่าต้องอนุมัติ) -----
  if p_discount_id is not null then
    select * into v_discount from public.discounts where id = p_discount_id and active;
    if not found then
      raise exception 'DISCOUNT_INVALID';
    end if;
    v_disc := public.calc_discount(v_subtotal, v_discount.kind, v_discount.value);

    -- คูปองสมาชิก (checkout_member_order ตั้งค่าไว้ในทรานแซกชันนี้) ถือว่าได้รับอนุญาตแล้ว
    if v_discount.requires_approval
       and coalesce(current_setting('pos.coupon_discount', true), '') = '' then
      if v_role in ('owner', 'manager') then
        if v_note is null then
          raise exception 'DISCOUNT_REASON_REQUIRED';
        end if;
      else
        if p_approval_code is null or btrim(p_approval_code) !~ '^[0-9]{6}$' then
          raise exception 'DISCOUNT_APPROVAL_REQUIRED';
        end if;
        select * into v_appr from public.approval_codes
         where branch_id = v_shift.branch_id and used_at is null and expires_at > now()
           and discount_id = p_discount_id
           and code_hash = encode(sha256(convert_to(btrim(p_approval_code), 'utf8')), 'hex')
         for update;
        if not found then
          raise exception 'APPROVAL_INVALID';
        end if;
        v_use_appr := true;
        v_note := coalesce(v_note, v_appr.reason);
      end if;
    end if;
  end if;
  v_total := (v_subtotal - v_disc)::integer;
  if v_total <= 0 then
    raise exception 'TOTAL_NOT_POSITIVE';
  end if;

  if p_method is null or p_method not in ('cash','transfer') then
    raise exception 'INVALID_METHOD';
  end if;
  if p_received_satang is null or p_received_satang <= 0 or p_received_satang > 1000000000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  if p_method = 'cash' then
    if p_received_satang < v_total then
      raise exception 'INSUFFICIENT_PAYMENT';
    end if;
    v_change := p_received_satang - v_total;
  else
    if p_received_satang <> v_total then
      raise exception 'TRANSFER_AMOUNT_MISMATCH';
    end if;
    v_change := 0;
  end if;

  if v_settings.customers_enabled and p_customer_id is not null then
    if not exists (select 1 from public.customers where id = p_customer_id and active) then
      raise exception 'CUSTOMER_NOT_FOUND';
    end if;
  else
    p_customer_id := null;
  end if;

  -- เลขที่ออเดอร์ต่อ "สาขา" ต่อวัน (ใน transaction เดียวกัน: rollback แล้วเลขไม่ข้าม)
  insert into public.order_counters(branch_id, business_date, last_no) values (v_shift.branch_id, v_bdate, 1)
  on conflict (branch_id, business_date) do update set last_no = public.order_counters.last_no + 1
  returning last_no into v_no;

  begin
    insert into public.orders(id, order_no, business_date, shift_id, employee_id, customer_id,
                              subtotal_satang, discount_id, discount_name, discount_satang,
                              total_satang, note, branch_id)
    values (v_order_id, v_no, v_bdate, v_shift.id, v_emp, p_customer_id,
            v_subtotal::integer, p_discount_id,
            v_discount.name, v_disc, v_total, v_note, v_shift.branch_id);

    for v_line_rec in select * from jsonb_array_elements(v_lines) loop
      v_order_item_id := gen_random_uuid();
      insert into public.order_items(id, order_id, product_id, product_name, category_name,
                                     unit_price_satang, addons, addon_unit_satang, quantity,
                                     line_total_satang)
      values (v_order_item_id, v_order_id, (v_line_rec->>'product_id')::uuid,
              v_line_rec->>'product_name', v_line_rec->>'category_name',
              (v_line_rec->>'unit_price_satang')::integer, v_line_rec->'addons',
              (v_line_rec->>'addon_unit_satang')::integer, (v_line_rec->>'quantity')::integer,
              (v_line_rec->>'line_total_satang')::integer);

      -- ตัดสต็อกตามสูตร เฉพาะวัตถุดิบของสาขาที่ขาย
      if v_settings.inventory_enabled then
        for v_recipe in
          select r.inventory_item_id, r.qty_per_unit
            from public.recipes r
            join public.inventory_items ii on ii.id = r.inventory_item_id
           where r.product_id = (v_line_rec->>'product_id')::uuid
             and ii.branch_id = v_shift.branch_id
        loop
          insert into public.stock_movements(inventory_item_id, kind, qty_delta, order_item_id, employee_id)
          values (v_recipe.inventory_item_id, 'sale',
                  -(v_recipe.qty_per_unit * (v_line_rec->>'quantity')::integer),
                  v_order_item_id, v_emp);
          update public.inventory_items
             set qty_on_hand = qty_on_hand - (v_recipe.qty_per_unit * (v_line_rec->>'quantity')::integer)
           where id = v_recipe.inventory_item_id;
        end loop;
      end if;
    end loop;

    insert into public.payments(order_id, shift_id, method, amount_satang, received_satang,
                                change_satang, reference, confirmed_by, idempotency_key)
    values (v_order_id, v_shift.id, p_method, v_total, p_received_satang, v_change,
            nullif(btrim(coalesce(p_reference, '')), ''), v_emp, p_idempotency_key);

    if v_use_appr then
      update public.approval_codes
         set used_at = now(), used_by = v_emp, used_order_id = v_order_id
       where id = v_appr.id;
    end if;
  exception when unique_violation then
    select order_id into v_existing from public.payments where idempotency_key = p_idempotency_key;
    if found then
      return v_existing;
    end if;
    raise;
  end;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'checkout', 'orders', v_order_id::text,
          jsonb_build_object('order_no', v_no, 'total_satang', v_total, 'method', p_method,
                             'branch_id', v_shift.branch_id)
          || case when v_use_appr then jsonb_build_object('approval_id', v_appr.id, 'approved_by', v_appr.created_by)
                  else '{}'::jsonb end);
  return v_order_id;
end $$;

-- ห่อ checkout_order เดิมสำหรับสมาชิก (ส่งต่อรหัสอนุมัติ; ส่วนลดจากคูปองไม่ต้องขอรหัส)
drop function public.checkout_member_order(uuid, uuid, jsonb, uuid, text, integer, text, uuid, text, uuid);
create or replace function public.checkout_member_order(
  p_idempotency_key uuid, p_shift_id uuid, p_items jsonb, p_discount_id uuid, p_method text,
  p_received_satang integer, p_reference text, p_customer_id uuid, p_note text, p_member_coupon_id uuid,
  p_approval_code text default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_existing uuid;
  k public.member_coupons;
  t public.coupon_templates;
  v_order uuid;
  v_sub integer;
  v_ocust uuid;
  v_cur_sort integer;
  v_min_sort integer;
begin
  v_emp := public.require_role(null);
  select order_id into v_existing from public.payments where idempotency_key = p_idempotency_key;
  if found then
    return v_existing;
  end if;
  if p_member_coupon_id is null then
    return public.checkout_order(p_idempotency_key, p_shift_id, p_items, p_discount_id, p_method,
                                 p_received_satang, p_reference, p_customer_id, p_note, p_approval_code);
  end if;
  if p_customer_id is null then
    raise exception 'COUPON_REQUIRES_MEMBER';
  end if;
  if not exists (select 1 from public.settings where customers_enabled) then
    raise exception 'CUSTOMERS_DISABLED';
  end if;

  select * into k from public.member_coupons where id = p_member_coupon_id for update;
  if not found then raise exception 'COUPON_NOT_FOUND'; end if;
  if k.customer_id <> p_customer_id then raise exception 'COUPON_NOT_OWNED'; end if;
  if k.status = 'used' then raise exception 'COUPON_ALREADY_USED'; end if;
  if k.status = 'cancelled' then raise exception 'COUPON_CANCELLED'; end if;
  if k.status = 'expired' or k.expires_at <= now() then raise exception 'COUPON_EXPIRED'; end if;
  if k.discount_id is not null and p_discount_id is not null then
    raise exception 'DISCOUNT_CONFLICT';
  end if;

  -- ส่วนลดที่มาจากคูปองได้รับอนุญาตแล้ว (ไม่ต้องใช้รหัสอนุมัติ) — มีผลเฉพาะทรานแซกชันนี้
  if k.discount_id is not null then
    perform set_config('pos.coupon_discount', k.id::text, true);
  end if;
  v_order := public.checkout_order(p_idempotency_key, p_shift_id, p_items, coalesce(k.discount_id, p_discount_id),
                                   p_method, p_received_satang, p_reference, p_customer_id, p_note, p_approval_code);
  perform set_config('pos.coupon_discount', '', true);
  select subtotal_satang, customer_id into v_sub, v_ocust from public.orders where id = v_order;
  if v_ocust is distinct from p_customer_id then
    raise exception 'CUSTOMER_NOT_FOUND';
  end if;
  if k.template_id is not null then
    select * into t from public.coupon_templates where id = k.template_id;
    if found then
      if t.min_spend_satang is not null and v_sub < t.min_spend_satang then
        raise exception 'COUPON_MIN_SPEND';
      end if;
      if t.min_tier_id is not null then
        select tt.sort_order into v_cur_sort from public.member_profiles p join public.membership_tiers tt on tt.id = p.tier_id
         where p.customer_id = p_customer_id;
        select sort_order into v_min_sort from public.membership_tiers where id = t.min_tier_id;
        if coalesce(v_cur_sort, 0) < v_min_sort then
          raise exception 'COUPON_TIER_NOT_ELIGIBLE';
        end if;
      end if;
    end if;
  end if;
  update public.member_coupons
     set status = 'used', used_at = now(), used_by = v_emp, used_order_id = v_order
   where id = k.id;
  perform public._event(p_customer_id, 'coupon_used', k.id::text, jsonb_build_object('title', k.title, 'order_id', v_order));
  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'coupon_redeem', 'member_coupons', k.id::text, jsonb_build_object('order_id', v_order));
  return v_order;
end $$;

-- สถานะการทำออเดอร์: ต้องเป็นสาขาที่เข้าถึงได้
create or replace function public.set_order_prep_status(
  p_order_id uuid, p_status text, p_note text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_order public.orders;
begin
  v_emp := public.require_role(null);
  if p_status is null or p_status not in ('preparing','done') then
    raise exception 'INVALID_STATUS';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'ORDER_NOT_FOUND';
  end if;
  perform public._assert_branch(v_order.branch_id);
  if public.auth_role() = 'cashier' and v_order.business_date <> public.bkk_today() then
    raise exception 'FORBIDDEN';
  end if;
  if v_order.prep_status = p_status then
    return;
  end if;

  update public.orders
     set prep_status = p_status,
         prepared_at = case when p_status = 'done' then now() else null end,
         prepared_by = case when p_status = 'done' then v_emp else null end
   where id = p_order_id;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'prep_status', 'orders', p_order_id::text,
          jsonb_build_object('from', v_order.prep_status, 'to', p_status, 'note', p_note));
end $$;

-- =====================================================================
-- คืนเงิน: ต้องเป็นผู้จัดการ/เจ้าของของสาขานั้น + เหตุผล + วงเงินผู้จัดการ
-- =====================================================================
create or replace function public.refund_order(
  p_idempotency_key uuid,
  p_order_id uuid,
  p_amount_satang integer,
  p_method text,
  p_reason text,
  p_shift_id uuid default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_order public.orders;
  v_shift public.shifts;
  v_refunded bigint;
  v_id uuid;
  v_new_status text;
  v_limit integer;
begin
  v_emp := public.require_role(array['owner','manager']);
  if p_idempotency_key is null then
    raise exception 'INVALID_INPUT: idempotency key is required';
  end if;

  select id into v_id from public.refunds where idempotency_key = p_idempotency_key;
  if found then
    return v_id;
  end if;

  if p_amount_satang is null or p_amount_satang <= 0 then
    raise exception 'INVALID_AMOUNT';
  end if;
  if p_method is null or p_method not in ('cash','transfer') then
    raise exception 'INVALID_METHOD';
  end if;
  if p_reason is null or length(btrim(p_reason)) = 0 then
    raise exception 'REASON_REQUIRED';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'ORDER_NOT_FOUND';
  end if;
  perform public._assert_branch(v_order.branch_id);

  select manager_refund_limit_satang into v_limit from public.settings;
  if v_limit is not null and p_amount_satang > v_limit and public.auth_role() = 'manager' then
    raise exception 'OWNER_APPROVAL_REQUIRED';
  end if;

  select coalesce(sum(amount_satang), 0) into v_refunded from public.refunds where order_id = p_order_id;
  if p_amount_satang > v_order.total_satang - v_refunded then
    raise exception 'REFUND_EXCEEDS_PAID';
  end if;

  v_shift := public.resolve_open_shift(p_shift_id, case when p_method = 'cash' then 'update' else 'share' end);
  if v_shift.id is not null and v_shift.branch_id <> v_order.branch_id then
    raise exception 'BRANCH_MISMATCH';
  end if;
  if p_method = 'cash' then
    if v_shift.id is null then
      raise exception 'NO_OPEN_SHIFT';
    end if;
    if p_amount_satang > (public.compute_shift_summary(v_shift.id)->>'expected_cash_satang')::bigint then
      raise exception 'INSUFFICIENT_DRAWER_CASH';
    end if;
  end if;

  begin
    insert into public.refunds(order_id, shift_id, amount_satang, method, reason, employee_id, idempotency_key, branch_id)
    values (p_order_id, v_shift.id, p_amount_satang, p_method, btrim(p_reason), v_emp, p_idempotency_key, v_order.branch_id)
    returning id into v_id;
  exception when unique_violation then
    select id into v_id from public.refunds where idempotency_key = p_idempotency_key;
    if found then
      return v_id;
    end if;
    raise;
  end;

  v_new_status := case when v_refunded + p_amount_satang >= v_order.total_satang
                       then 'refunded' else 'partially_refunded' end;
  update public.orders set payment_status = v_new_status where id = p_order_id;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'refund', 'orders', p_order_id::text,
          jsonb_build_object('refund_id', v_id, 'amount_satang', p_amount_satang,
                             'method', p_method, 'reason', btrim(p_reason), 'branch_id', v_order.branch_id));
  return v_id;
end $$;

-- =====================================================================
-- เงินเข้า-ออก
-- =====================================================================
drop function public.record_cash_movement(uuid, text, text, integer, text, text, uuid);
create or replace function public.record_cash_movement(
  p_idempotency_key uuid,
  p_direction text,
  p_channel text,
  p_amount_satang integer,
  p_category text,
  p_note text default null,
  p_shift_id uuid default null,
  p_branch_id uuid default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_shift public.shifts;
  v_id uuid;
  v_branch uuid;
begin
  v_emp := public.require_role(null);
  if p_idempotency_key is null then
    raise exception 'INVALID_INPUT: idempotency key is required';
  end if;
  select id into v_id from public.cash_movements where idempotency_key = p_idempotency_key;
  if found then
    return v_id;
  end if;

  if p_direction is null or p_direction not in ('in','out') then
    raise exception 'INVALID_DIRECTION';
  end if;
  if p_channel is null or p_channel not in ('cash','transfer') then
    raise exception 'INVALID_METHOD';
  end if;
  if p_amount_satang is null or p_amount_satang <= 0 or p_amount_satang > 1000000000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  if p_category is null or length(btrim(p_category)) = 0 then
    raise exception 'REASON_REQUIRED';
  end if;

  v_shift := public.resolve_open_shift(
    p_shift_id, case when p_channel = 'cash' and p_direction = 'out' then 'update' else 'share' end);
  if p_channel = 'cash' and v_shift.id is null then
    raise exception 'NO_OPEN_SHIFT';
  end if;
  if p_channel = 'cash' and p_direction = 'out' then
    if p_amount_satang > (public.compute_shift_summary(v_shift.id)->>'expected_cash_satang')::bigint then
      raise exception 'INSUFFICIENT_DRAWER_CASH';
    end if;
  end if;

  v_branch := coalesce(v_shift.branch_id, p_branch_id, public.auth_branch_id());
  if v_branch is null then
    raise exception 'BRANCH_REQUIRED';
  end if;
  if p_branch_id is not null and v_shift.id is not null and p_branch_id <> v_shift.branch_id then
    raise exception 'BRANCH_MISMATCH';
  end if;
  perform public._assert_branch(v_branch);

  begin
    insert into public.cash_movements(shift_id, direction, channel, amount_satang, category, note,
                                      employee_id, idempotency_key, branch_id)
    values (v_shift.id, p_direction, p_channel, p_amount_satang, btrim(p_category),
            nullif(btrim(coalesce(p_note, '')), ''), v_emp, p_idempotency_key, v_branch)
    returning id into v_id;
  exception when unique_violation then
    select id into v_id from public.cash_movements where idempotency_key = p_idempotency_key;
    if found then
      return v_id;
    end if;
    raise;
  end;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'cash_movement', 'cash_movements', v_id::text,
          jsonb_build_object('direction', p_direction, 'channel', p_channel,
                             'amount_satang', p_amount_satang, 'category', btrim(p_category),
                             'branch_id', v_branch));
  return v_id;
end $$;

create or replace function public.reverse_cash_movement(
  p_idempotency_key uuid, p_movement_id uuid, p_reason text, p_shift_id uuid default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_orig public.cash_movements;
  v_shift public.shifts;
  v_dir text;
  v_id uuid;
begin
  v_emp := public.require_role(array['owner','manager']);
  select id into v_id from public.cash_movements where idempotency_key = p_idempotency_key;
  if found then
    return v_id;
  end if;
  if p_reason is null or length(btrim(p_reason)) = 0 then
    raise exception 'REASON_REQUIRED';
  end if;

  select * into v_orig from public.cash_movements where id = p_movement_id;
  if not found then
    raise exception 'MOVEMENT_NOT_FOUND';
  end if;
  perform public._assert_branch(v_orig.branch_id);
  if v_orig.reverses_id is not null then
    raise exception 'ALREADY_REVERSED: a reversal cannot be reversed';
  end if;
  if exists (select 1 from public.cash_movements where reverses_id = p_movement_id) then
    raise exception 'ALREADY_REVERSED';
  end if;

  v_dir := case when v_orig.direction = 'in' then 'out' else 'in' end;
  v_shift := public.resolve_open_shift(
    p_shift_id, case when v_orig.channel = 'cash' and v_dir = 'out' then 'update' else 'share' end);
  if v_shift.id is not null and v_shift.branch_id <> v_orig.branch_id then
    raise exception 'BRANCH_MISMATCH';
  end if;
  if v_orig.channel = 'cash' and v_shift.id is null then
    raise exception 'NO_OPEN_SHIFT';
  end if;
  if v_orig.channel = 'cash' and v_dir = 'out' then
    if v_orig.amount_satang > (public.compute_shift_summary(v_shift.id)->>'expected_cash_satang')::bigint then
      raise exception 'INSUFFICIENT_DRAWER_CASH';
    end if;
  end if;

  begin
    insert into public.cash_movements(shift_id, direction, channel, amount_satang, category, note,
                                      employee_id, reverses_id, idempotency_key, branch_id)
    values (v_shift.id, v_dir, v_orig.channel, v_orig.amount_satang,
            'กลับรายการ: ' || v_orig.category, btrim(p_reason), v_emp, v_orig.id, p_idempotency_key,
            v_orig.branch_id)
    returning id into v_id;
  exception when unique_violation then
    select id into v_id from public.cash_movements where idempotency_key = p_idempotency_key;
    if found then
      return v_id;
    end if;
    raise exception 'ALREADY_REVERSED';
  end;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'reverse_cash_movement', 'cash_movements', v_id::text,
          jsonb_build_object('reverses', p_movement_id, 'reason', btrim(p_reason), 'branch_id', v_orig.branch_id));
  return v_id;
end $$;

-- =====================================================================
-- สต็อก: ปรับได้เฉพาะวัตถุดิบของสาขาที่เข้าถึงได้
-- =====================================================================
create or replace function public.adjust_stock(
  p_item_id uuid, p_kind text, p_qty numeric, p_note text default null
) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_delta numeric;
  v_branch uuid;
begin
  v_emp := public.require_role(array['owner','manager']);
  if p_kind is null or p_kind not in ('receive','waste','adjust') then
    raise exception 'INVALID_KIND';
  end if;
  if p_qty is null or p_qty = 0 or abs(p_qty) > 1000000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  v_delta := case p_kind
    when 'receive' then abs(p_qty)
    when 'waste'   then -abs(p_qty)
    else p_qty end;

  select branch_id into v_branch from public.inventory_items where id = p_item_id for update;
  if not found then
    raise exception 'ITEM_NOT_FOUND';
  end if;
  perform public._assert_branch(v_branch);
  insert into public.stock_movements(inventory_item_id, kind, qty_delta, note, employee_id)
  values (p_item_id, p_kind, v_delta, nullif(btrim(coalesce(p_note, '')), ''), v_emp);
  update public.inventory_items set qty_on_hand = qty_on_hand + v_delta where id = p_item_id;
end $$;

-- =====================================================================
-- รายงาน: sales_report ต่อสาขา (p_branch = null → ทุกสาขาที่เข้าถึงได้)
-- =====================================================================
drop function public.sales_report(date, date);
create or replace function public.sales_report(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_summary jsonb;
  v_ids uuid[];
begin
  perform public.require_role(array['owner','manager']);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'INVALID_RANGE';
  end if;
  if p_branch is not null then
    perform public._assert_branch(p_branch);
    v_ids := array[p_branch];
  else
    v_ids := array(select b.id from public.branches b where public.can_access_branch(b.id));
  end if;

  select jsonb_build_object(
      'gross_satang', coalesce(sum(o.subtotal_satang), 0),
      'discounts_satang', coalesce(sum(o.discount_satang), 0),
      'order_count', count(*),
      'discounted_order_count', count(*) filter (where o.discount_satang > 0)
    ) into v_summary
    from public.orders o where o.business_date between p_from and p_to and o.branch_id = any(v_ids);

  v_summary := v_summary || jsonb_build_object(
    'refunds_satang', (select coalesce(sum(r.amount_satang), 0) from public.refunds r
                        where (r.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and r.branch_id = any(v_ids)));
  v_summary := v_summary || jsonb_build_object(
    'net_satang', (v_summary->>'gross_satang')::bigint - (v_summary->>'discounts_satang')::bigint
                  - (v_summary->>'refunds_satang')::bigint,
    'avg_order_satang', case when (v_summary->>'order_count')::bigint = 0 then 0
        else round(((v_summary->>'gross_satang')::numeric - (v_summary->>'discounts_satang')::numeric)
                   / (v_summary->>'order_count')::numeric) end);

  return jsonb_build_object(
    'from', p_from, 'to', p_to, 'branch_id', p_branch,
    'summary', v_summary,
    'by_payment', coalesce((
      select jsonb_agg(x order by x->>'method') from (
        select jsonb_build_object('method', p.method, 'orders', count(*), 'amount_satang', sum(p.amount_satang)) as x
          from public.payments p join public.orders o on o.id = p.order_id
         where o.business_date between p_from and p_to and o.branch_id = any(v_ids) group by p.method) q), '[]'::jsonb),
    'refunds_by_method', coalesce((
      select jsonb_agg(x order by x->>'method') from (
        select jsonb_build_object('method', r.method, 'count', count(*), 'amount_satang', sum(r.amount_satang)) as x
          from public.refunds r
         where (r.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and r.branch_id = any(v_ids) group by r.method) q), '[]'::jsonb),
    'by_product', coalesce((
      select jsonb_agg(x order by (x->>'gross_satang')::bigint desc) from (
        select jsonb_build_object('product_name', i.product_name, 'category_name', i.category_name,
                                  'quantity', sum(i.quantity), 'gross_satang', sum(i.line_total_satang)) as x
          from public.order_items i join public.orders o on o.id = i.order_id
         where o.business_date between p_from and p_to and o.branch_id = any(v_ids)
         group by i.product_name, i.category_name) q), '[]'::jsonb),
    'by_category', coalesce((
      select jsonb_agg(x order by (x->>'gross_satang')::bigint desc) from (
        select jsonb_build_object('category_name', i.category_name,
                                  'quantity', sum(i.quantity), 'gross_satang', sum(i.line_total_satang)) as x
          from public.order_items i join public.orders o on o.id = i.order_id
         where o.business_date between p_from and p_to and o.branch_id = any(v_ids)
         group by i.category_name) q), '[]'::jsonb),
    'by_employee', coalesce((
      select jsonb_agg(x order by (x->>'gross_satang')::bigint desc) from (
        select jsonb_build_object('employee_name', e.name, 'orders', count(*),
                                  'gross_satang', sum(o.subtotal_satang),
                                  'discounts_satang', sum(o.discount_satang)) as x
          from public.orders o join public.employees e on e.id = o.employee_id
         where o.business_date between p_from and p_to and o.branch_id = any(v_ids) group by e.id, e.name) q), '[]'::jsonb),
    'by_shift', coalesce((
      select jsonb_agg(x order by x->>'opened_at') from (
        select jsonb_build_object(
                 'shift_id', s.id, 'opened_at', s.opened_at, 'closed_at', s.closed_at, 'status', s.status,
                 'opened_by', e.name,
                 'orders', (select count(*) from public.orders o where o.shift_id = s.id),
                 'gross_satang', (select coalesce(sum(o.subtotal_satang),0) from public.orders o where o.shift_id = s.id),
                 'discounts_satang', (select coalesce(sum(o.discount_satang),0) from public.orders o where o.shift_id = s.id),
                 'refunds_satang', (select coalesce(sum(r.amount_satang),0) from public.refunds r where r.shift_id = s.id),
                 'expected_cash_satang', s.expected_cash_satang,
                 'counted_cash_satang', s.counted_cash_satang,
                 'variance_satang', s.variance_satang) as x
          from public.shifts s join public.employees e on e.id = s.opened_by
         where (s.opened_at at time zone 'Asia/Bangkok')::date between p_from and p_to and s.branch_id = any(v_ids)) q), '[]'::jsonb),
    'discount_orders', coalesce((
      select jsonb_agg(x order by x->>'created_at' desc) from (
        select jsonb_build_object('order_id', o.id, 'order_no', o.order_no, 'business_date', o.business_date,
                                  'created_at', o.created_at, 'discount_name', o.discount_name,
                                  'discount_satang', o.discount_satang, 'subtotal_satang', o.subtotal_satang,
                                  'total_satang', o.total_satang) as x
          from public.orders o
         where o.business_date between p_from and p_to and o.branch_id = any(v_ids) and o.discount_satang > 0
         order by o.created_at desc limit 200) q), '[]'::jsonb),
    'refund_history', coalesce((
      select jsonb_agg(x order by x->>'created_at' desc) from (
        select jsonb_build_object('id', r.id, 'created_at', r.created_at, 'order_no', o.order_no,
                                  'business_date', o.business_date, 'amount_satang', r.amount_satang,
                                  'method', r.method, 'reason', r.reason, 'employee_name', e.name) as x
          from public.refunds r
          join public.orders o on o.id = r.order_id
          join public.employees e on e.id = r.employee_id
         where (r.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and r.branch_id = any(v_ids)
         order by r.created_at desc limit 200) q), '[]'::jsonb),
    'movements', jsonb_build_object(
      'cash_in_satang',      (select coalesce(sum(m.amount_satang),0) from public.cash_movements m where m.channel='cash' and m.direction='in'
                                and (m.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and m.branch_id = any(v_ids)),
      'cash_out_satang',     (select coalesce(sum(m.amount_satang),0) from public.cash_movements m where m.channel='cash' and m.direction='out'
                                and (m.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and m.branch_id = any(v_ids)),
      'transfer_in_satang',  (select coalesce(sum(m.amount_satang),0) from public.cash_movements m where m.channel='transfer' and m.direction='in'
                                and (m.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and m.branch_id = any(v_ids)),
      'transfer_out_satang', (select coalesce(sum(m.amount_satang),0) from public.cash_movements m where m.channel='transfer' and m.direction='out'
                                and (m.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and m.branch_id = any(v_ids)))
  );
end $$;

-- ภาพรวมแต่ละสาขา + งานรอตรวจสอบ
create or replace function public.branch_overview(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.require_role(array['owner','manager']);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'INVALID_RANGE';
  end if;
  return coalesce((
    select jsonb_agg(x order by x->>'code') from (
      select jsonb_build_object(
        'branch_id', b.id, 'code', b.code, 'name', b.name, 'active', b.active,
        'order_count',   (select count(*) from public.orders o where o.branch_id = b.id and o.business_date between p_from and p_to),
        'gross_satang',  (select coalesce(sum(o.subtotal_satang), 0) from public.orders o where o.branch_id = b.id and o.business_date between p_from and p_to),
        'discounts_satang', (select coalesce(sum(o.discount_satang), 0) from public.orders o where o.branch_id = b.id and o.business_date between p_from and p_to),
        'refunds_satang', (select coalesce(sum(r.amount_satang), 0) from public.refunds r where r.branch_id = b.id
                            and (r.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to),
        'cash_out_satang', (select coalesce(sum(m.amount_satang), 0) from public.cash_movements m where m.branch_id = b.id
                            and m.channel = 'cash' and m.direction = 'out'
                            and (m.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to),
        'variance_satang', (select coalesce(sum(s.variance_satang), 0) from public.shifts s where s.branch_id = b.id and s.status = 'closed'
                            and (s.opened_at at time zone 'Asia/Bangkok')::date between p_from and p_to),
        'open_shifts',   (select count(*) from public.shifts s where s.branch_id = b.id and s.status = 'open'),
        'pending_reviews', (select count(*) from public.shift_reviews v where v.branch_id = b.id and v.status = 'pending')
      ) as x
      from public.branches b
      where public.can_access_branch(b.id)
    ) q), '[]'::jsonb);
end $$;

-- รายงานความผิดปกติต่อพนักงาน (กฎคงที่ ตรวจสอบย้อนได้; ผลเป็น "สัญญาณให้ตรวจ" ไม่ใช่ข้อสรุปว่าทุจริต)
--   discount_heavy : ส่วนลดต่อยอดขายของพนักงาน ≥ 10% และ ≥ 2 เท่าของค่าเฉลี่ยสาขา
--   refund_heavy   : คืนเงิน ≥ 3 ครั้ง หรือ ≥ 5% ของยอดขาย
--   cash_out_heavy : เงินสดออก ≥ 5% ของยอดขาย
--   variance       : ปิดกะที่เงินสดไม่ตรงเกินเกณฑ์ ≥ 1 ครั้ง
create or replace function public.anomaly_report(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_ids uuid[];
  v_tol integer;
begin
  perform public.require_role(array['owner','manager']);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'INVALID_RANGE';
  end if;
  if p_branch is not null then
    perform public._assert_branch(p_branch);
    v_ids := array[p_branch];
  else
    v_ids := array(select b.id from public.branches b where public.can_access_branch(b.id));
  end if;
  select variance_tolerance_satang into v_tol from public.settings;

  return jsonb_build_object(
    'from', p_from, 'to', p_to, 'branch_id', p_branch,
    'rules', jsonb_build_object('discount_rate_pct', 10, 'discount_vs_avg', 2, 'refund_count', 3,
                                'refund_rate_pct', 5, 'cash_out_rate_pct', 5, 'variance_tolerance_satang', v_tol),
    'employees', coalesce((
      with e as (
        select e.id, e.name, e.role, e.branch_id,
          (select count(*) from public.orders o where o.employee_id = e.id and o.business_date between p_from and p_to and o.branch_id = any(v_ids)) as orders,
          (select coalesce(sum(o.subtotal_satang), 0) from public.orders o where o.employee_id = e.id and o.business_date between p_from and p_to and o.branch_id = any(v_ids)) as gross,
          (select coalesce(sum(o.discount_satang), 0) from public.orders o where o.employee_id = e.id and o.business_date between p_from and p_to and o.branch_id = any(v_ids)) as disc,
          (select count(*) from public.refunds r where r.employee_id = e.id and (r.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and r.branch_id = any(v_ids)) as refunds,
          (select coalesce(sum(r.amount_satang), 0) from public.refunds r where r.employee_id = e.id and (r.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and r.branch_id = any(v_ids)) as refund_sum,
          (select coalesce(sum(m.amount_satang), 0) from public.cash_movements m where m.employee_id = e.id and m.channel = 'cash' and m.direction = 'out' and m.reverses_id is null
             and (m.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and m.branch_id = any(v_ids)) as cash_out,
          (select count(*) from public.shifts s where s.closed_by = e.id and s.status = 'closed' and s.variance_satang <> 0 and abs(s.variance_satang) > v_tol
             and (s.opened_at at time zone 'Asia/Bangkok')::date between p_from and p_to and s.branch_id = any(v_ids)) as variance_shifts,
          (select coalesce(sum(s.variance_satang), 0) from public.shifts s where s.closed_by = e.id and s.status = 'closed'
             and (s.opened_at at time zone 'Asia/Bangkok')::date between p_from and p_to and s.branch_id = any(v_ids)) as variance_sum
        from public.employees e
      ), tot as (
        select coalesce(sum(gross), 0) as g, coalesce(sum(disc), 0) as d from e
      )
      select jsonb_agg(jsonb_build_object(
          'employee_id', e.id, 'name', e.name, 'role', e.role, 'branch_id', e.branch_id,
          'orders', e.orders, 'gross_satang', e.gross, 'discounts_satang', e.disc,
          'refund_count', e.refunds, 'refund_satang', e.refund_sum, 'cash_out_satang', e.cash_out,
          'variance_shifts', e.variance_shifts, 'variance_satang', e.variance_sum,
          'flags', to_jsonb(array_remove(array[
            case when e.gross > 0 and e.disc * 100 >= e.gross * 10
                      and (tot.g = 0 or e.disc::numeric * tot.g >= 2 * tot.d::numeric * e.gross) then 'discount_heavy' end,
            case when e.refunds >= 3 or (e.gross > 0 and e.refund_sum * 100 >= e.gross * 5) then 'refund_heavy' end,
            case when e.gross > 0 and e.cash_out * 100 >= e.gross * 5 then 'cash_out_heavy' end,
            case when e.variance_shifts >= 1 then 'variance' end
          ], null))
        ) order by e.gross desc)
      from e, tot
      where e.orders > 0 or e.refunds > 0 or e.cash_out > 0 or e.variance_shifts > 0
    ), '[]'::jsonb),
    'pending_reviews', coalesce((
      select jsonb_agg(jsonb_build_object('shift_id', v.shift_id, 'branch_id', v.branch_id,
                                          'variance_satang', v.variance_satang, 'created_at', v.created_at,
                                          'closed_by', c.name) order by v.created_at desc)
        from public.shift_reviews v
        join public.shifts s on s.id = v.shift_id
        left join public.employees c on c.id = s.closed_by
       where v.status = 'pending' and v.branch_id = any(v_ids)), '[]'::jsonb)
  );
end $$;

-- =====================================================================
-- RLS: จำกัดการอ่านตามสาขา
-- =====================================================================
alter table public.branches        enable row level security;
alter table public.approval_codes  enable row level security;
alter table public.shift_reviews   enable row level security;

create policy branches_select on public.branches for select to authenticated
  using (public.can_access_branch(id));
create policy branches_update on public.branches for update to authenticated
  using (public.has_role(array['owner'])) with check (public.has_role(array['owner']));
-- approval_codes: ไม่มี policy = เข้าถึงตรงไม่ได้ (ฟังก์ชัน SECURITY DEFINER เท่านั้น)
create policy shift_reviews_select on public.shift_reviews for select to authenticated
  using (public.has_role(array['owner','manager']) and public.can_access_branch(branch_id));

drop policy employees_select on public.employees;
create policy employees_select on public.employees for select to authenticated
  using (id = auth.uid()
         or public.has_role(array['owner'])
         or (public.has_role(array['manager']) and branch_id = public.auth_branch_id()));

drop policy registers_select on public.registers;
create policy registers_select on public.registers for select to authenticated
  using (public.auth_employee_id() is not null and public.can_access_branch(branch_id));

drop policy inventory_items_select on public.inventory_items;
drop policy inventory_items_write on public.inventory_items;
create policy inventory_items_select on public.inventory_items for select to authenticated
  using (public.has_role(array['owner','manager']) and public.can_access_branch(branch_id));
create policy inventory_items_write on public.inventory_items for all to authenticated
  using (public.has_role(array['owner','manager']) and public.can_access_branch(branch_id))
  with check (public.has_role(array['owner','manager']) and public.can_access_branch(branch_id));

drop policy recipes_select on public.recipes;
drop policy recipes_write on public.recipes;
create policy recipes_select on public.recipes for select to authenticated
  using (public.has_role(array['owner','manager'])
         and exists (select 1 from public.inventory_items i where i.id = recipes.inventory_item_id));
create policy recipes_write on public.recipes for all to authenticated
  using (public.has_role(array['owner','manager'])
         and exists (select 1 from public.inventory_items i where i.id = recipes.inventory_item_id))
  with check (public.has_role(array['owner','manager'])
         and exists (select 1 from public.inventory_items i where i.id = recipes.inventory_item_id));

drop policy stock_movements_select on public.stock_movements;
create policy stock_movements_select on public.stock_movements for select to authenticated
  using (public.has_role(array['owner','manager'])
         and exists (select 1 from public.inventory_items i where i.id = stock_movements.inventory_item_id));

-- แคชเชียร์เห็นเฉพาะกะที่ "เปิดอยู่" ของสาขาตัวเอง (ไม่เห็นสรุป/ผลต่างของกะที่ปิดแล้ว)
drop policy shifts_select on public.shifts;
create policy shifts_select on public.shifts for select to authenticated
  using (
    public.can_access_branch(branch_id)
    and (public.has_role(array['owner','manager'])
         or (public.auth_employee_id() is not null and status = 'open'))
  );

drop policy orders_select on public.orders;
create policy orders_select on public.orders for select to authenticated
  using (
    public.can_access_branch(branch_id)
    and (public.has_role(array['owner','manager'])
         or (public.auth_employee_id() is not null and business_date = public.bkk_today()))
  );

drop policy refunds_select on public.refunds;
create policy refunds_select on public.refunds for select to authenticated
  using (
    public.can_access_branch(branch_id)
    and (public.has_role(array['owner','manager'])
         or (public.auth_employee_id() is not null
             and (created_at at time zone 'Asia/Bangkok')::date = public.bkk_today()))
  );

drop policy cash_movements_select on public.cash_movements;
create policy cash_movements_select on public.cash_movements for select to authenticated
  using (
    public.can_access_branch(branch_id)
    and (public.has_role(array['owner','manager'])
         or (public.auth_employee_id() is not null
             and (created_at at time zone 'Asia/Bangkok')::date = public.bkk_today()))
  );

-- =====================================================================
-- Grants
-- =====================================================================
revoke insert, delete, truncate on public.branches from authenticated;
revoke update on public.branches from authenticated;
grant update (name) on public.branches to authenticated;   -- เปลี่ยนชื่อได้ (เจ้าของ ผ่าน policy); เปิด/ปิดใช้ผ่านฟังก์ชัน
revoke insert, update, delete, truncate on public.approval_codes, public.shift_reviews from authenticated;
revoke all on public.approval_codes from authenticated;

revoke update on public.employees from authenticated;
grant update (name, role, active, branch_id) on public.employees to authenticated;

grant execute on function public.auth_branch_id()                                   to authenticated;
grant execute on function public.can_access_branch(uuid)                            to authenticated;
grant execute on function public.create_branch(text, text)                          to authenticated;
grant execute on function public.set_branch_active(uuid, boolean)                   to authenticated;
grant execute on function public.review_shift_variance(uuid, text)                  to authenticated;
grant execute on function public.create_discount_approval(uuid, text, uuid)         to authenticated;
grant execute on function public.checkout_order(uuid, uuid, jsonb, uuid, text, integer, text, uuid, text, text)
                                                                                    to authenticated;
grant execute on function public.checkout_member_order(uuid, uuid, jsonb, uuid, text, integer, text, uuid, text, uuid, text)
                                                                                    to authenticated;
grant execute on function public.record_cash_movement(uuid, text, text, integer, text, text, uuid, uuid)
                                                                                    to authenticated;
grant execute on function public.sales_report(date, date, uuid)                     to authenticated;
grant execute on function public.branch_overview(date, date)                        to authenticated;
grant execute on function public.anomaly_report(date, date, uuid)                   to authenticated;
-- ฟังก์ชันใหม่/สร้างใหม่ต้องปิดทางเข้า anon/public เอง (ACL เริ่มต้นเปิดให้) และฟังก์ชันภายในไม่เปิดให้ authenticated
revoke execute on function
  public.auth_branch_id(), public.can_access_branch(uuid),
  public.create_branch(text, text), public.set_branch_active(uuid, boolean),
  public.review_shift_variance(uuid, text), public.create_discount_approval(uuid, text, uuid),
  public.checkout_order(uuid, uuid, jsonb, uuid, text, integer, text, uuid, text, text),
  public.checkout_member_order(uuid, uuid, jsonb, uuid, text, integer, text, uuid, text, uuid, text),
  public.record_cash_movement(uuid, text, text, integer, text, text, uuid, uuid),
  public.sales_report(date, date, uuid), public.branch_overview(date, date),
  public.anomaly_report(date, date, uuid)
  from public, anon;
revoke execute on function
  public._assert_branch(uuid), public._redact_cash(jsonb),
  public.shifts_branch_check(), public.orders_branch_check(), public.refunds_branch_check(),
  public.cash_movements_branch_check(), public.employees_branch_guard(), public.shift_reviews_guard()
  from public, anon, authenticated;
-- _assert_branch / _redact_cash ใช้ภายในฟังก์ชันเท่านั้น

commit;
