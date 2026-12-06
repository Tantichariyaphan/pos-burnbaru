-- 0008: การเงินเจ้าของร้าน
--  * finance_entries: รายการในบัญชีธนาคารที่ไม่ผ่านกะ POS (ค่าเช่า ค่าไฟ เงินเดือน เงินเจ้าของ ฝากเงิน ฯลฯ) — เพิ่มอย่างเดียว แก้ไม่ได้ ย้อนด้วยรายการกลับ
--  * finance_balance_checks: บันทึกยอดบัญชีที่นับ/เห็นจริง เทียบกับยอดที่ระบบคำนวณ — เพิ่มอย่างเดียว
--  * finance_summary(): สรุปรายเดือน (เฉพาะเจ้าของ)
-- หมวดค่าใช้จ่ายถูกกำหนดตายตัวในฟังก์ชัน _finance_expense_categories()
begin;

create or replace function public._finance_expense_categories() returns text[]
language sql immutable as $$
  select array['ต้นทุนวัตถุดิบ','ค่าแรง','ค่าเช่า','ค่าน้ำไฟ','ค่าอุปกรณ์','ค่าของใช้สิ้นเปลือง','ค่าส่งของ','ค่าการตลาด','อื่นๆ']
$$;

create table public.finance_entries (
  id               uuid primary key default gen_random_uuid(),
  branch_id        uuid references public.branches(id) on delete restrict,   -- null = ส่วนกลาง
  entry_date       date not null,
  direction        text not null check (direction in ('in','out')),
  kind             text not null check (kind in
                     ('expense','capital','owner_in','owner_out','deposit','other_in','other_out','pending','adjustment','opening')),
  category         text,
  amount_satang    integer not null check (amount_satang > 0 and amount_satang <= 1000000000),
  note             text,
  employee_id      uuid not null references public.employees(id) on delete restrict,
  reverses_id      uuid unique references public.finance_entries(id) on delete restrict,
  idempotency_key  uuid not null unique,
  created_at       timestamptz not null default now(),
  check (kind <> 'expense' or category is not null),
  check (kind <> 'capital' or note is not null)
);
create index finance_entries_date_idx on public.finance_entries(entry_date);
create trigger finance_entries_immutable before update or delete on public.finance_entries
  for each row execute function public.forbid_modify();

create table public.finance_balance_checks (
  id                  uuid primary key default gen_random_uuid(),
  check_date          date not null,
  actual_bank_satang  bigint not null,
  system_bank_satang  bigint not null,
  note                text,
  employee_id         uuid not null references public.employees(id) on delete restrict,
  created_at          timestamptz not null default now()
);
create index finance_balance_checks_date_idx on public.finance_balance_checks(check_date desc);
create trigger finance_balance_checks_immutable before update or delete on public.finance_balance_checks
  for each row execute function public.forbid_modify();

alter table public.finance_entries enable row level security;
alter table public.finance_balance_checks enable row level security;
create policy finance_entries_select on public.finance_entries for select to authenticated
  using (public.has_role(array['owner']));
create policy finance_balance_checks_select on public.finance_balance_checks for select to authenticated
  using (public.has_role(array['owner']));
revoke all on public.finance_entries, public.finance_balance_checks from anon;
revoke insert, update, delete, truncate on public.finance_entries, public.finance_balance_checks from authenticated;

-- ยอดบัญชีที่ระบบคำนวณ ณ สิ้นวัน p_until (ทุกสาขารวมกัน)
create or replace function public._finance_bank_balance(p_until date) returns bigint
language sql stable security definer set search_path = public as $$
  select
    coalesce((select sum(p.amount_satang) from public.payments p join public.orders o on o.id = p.order_id
               where p.method = 'transfer' and o.business_date <= p_until), 0)
  - coalesce((select sum(r.amount_satang) from public.refunds r
               where r.method = 'transfer' and (r.created_at at time zone 'Asia/Bangkok')::date <= p_until), 0)
  + coalesce((select sum(case when m.direction = 'in' then m.amount_satang else -m.amount_satang end)
                from public.cash_movements m
               where m.channel = 'transfer' and (m.created_at at time zone 'Asia/Bangkok')::date <= p_until), 0)
  + coalesce((select sum(case when e.direction = 'in' then e.amount_satang else -e.amount_satang end)
                from public.finance_entries e where e.entry_date <= p_until), 0)
$$;

create or replace function public.finance_add_entry(
  p_idempotency_key uuid,
  p_entry_date date,
  p_direction text,
  p_kind text,
  p_category text,
  p_amount_satang integer,
  p_note text default null,
  p_branch uuid default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_id uuid;
  v_cat text := nullif(btrim(coalesce(p_category, '')), '');
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  v_emp := public.require_role(array['owner']);
  if p_idempotency_key is null then
    raise exception 'INVALID_INPUT: idempotency key is required';
  end if;
  select id into v_id from public.finance_entries where idempotency_key = p_idempotency_key;
  if found then
    return v_id;
  end if;
  if p_entry_date is null or p_entry_date > public.bkk_today() or p_entry_date < public.bkk_today() - 800 then
    raise exception 'INVALID_DATE';
  end if;
  if p_direction is null or p_direction not in ('in','out') then
    raise exception 'INVALID_DIRECTION';
  end if;
  if p_kind is null or p_kind not in ('expense','capital','owner_in','owner_out','deposit','other_in','other_out','pending','adjustment','opening') then
    raise exception 'INVALID_KIND';
  end if;
  if (p_kind in ('expense','capital','owner_out','other_out') and p_direction <> 'out')
     or (p_kind in ('owner_in','deposit','other_in','opening') and p_direction <> 'in') then
    raise exception 'INVALID_DIRECTION';
  end if;
  if p_amount_satang is null or p_amount_satang <= 0 or p_amount_satang > 1000000000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  if p_kind = 'expense' and (v_cat is null or not (v_cat = any(public._finance_expense_categories()))) then
    raise exception 'INVALID_CATEGORY';
  end if;
  if p_kind <> 'expense' then
    v_cat := null;
  end if;
  if p_kind in ('capital','pending','adjustment','other_in','other_out','owner_in','owner_out') and v_note is null then
    raise exception 'REASON_REQUIRED';
  end if;
  if p_branch is not null and not exists (select 1 from public.branches where id = p_branch) then
    raise exception 'BRANCH_NOT_FOUND';
  end if;

  begin
    insert into public.finance_entries(branch_id, entry_date, direction, kind, category, amount_satang, note, employee_id, idempotency_key)
    values (p_branch, p_entry_date, p_direction, p_kind, v_cat, p_amount_satang, v_note, v_emp, p_idempotency_key)
    returning id into v_id;
  exception when unique_violation then
    select id into v_id from public.finance_entries where idempotency_key = p_idempotency_key;
    if found then
      return v_id;
    end if;
    raise;
  end;

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'finance_entry', 'finance_entries', v_id::text,
          jsonb_build_object('kind', p_kind, 'direction', p_direction, 'amount_satang', p_amount_satang, 'category', v_cat));
  return v_id;
end $$;

-- ย้อนรายการ: สร้างรายการตรงข้ามอ้างอิงรายการเดิม
create or replace function public.finance_reverse_entry(p_idempotency_key uuid, p_entry_id uuid, p_reason text)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_orig public.finance_entries;
  v_id uuid;
begin
  v_emp := public.require_role(array['owner']);
  if p_idempotency_key is null then
    raise exception 'INVALID_INPUT: idempotency key is required';
  end if;
  select id into v_id from public.finance_entries where idempotency_key = p_idempotency_key;
  if found then
    return v_id;
  end if;
  if p_reason is null or length(btrim(p_reason)) = 0 then
    raise exception 'REASON_REQUIRED';
  end if;
  select * into v_orig from public.finance_entries where id = p_entry_id for update;
  if not found then
    raise exception 'ENTRY_NOT_FOUND';
  end if;
  if v_orig.reverses_id is not null then
    raise exception 'ALREADY_REVERSED';
  end if;
  if exists (select 1 from public.finance_entries where reverses_id = p_entry_id) then
    raise exception 'ALREADY_REVERSED';
  end if;
  insert into public.finance_entries(branch_id, entry_date, direction, kind, category, amount_satang, note,
                                     employee_id, reverses_id, idempotency_key)
  values (v_orig.branch_id, public.bkk_today(),
          case when v_orig.direction = 'in' then 'out' else 'in' end,
          v_orig.kind, v_orig.category, v_orig.amount_satang, btrim(p_reason),
          v_emp, p_entry_id, p_idempotency_key)
  returning id into v_id;
  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp, 'finance_reverse', 'finance_entries', v_id::text, jsonb_build_object('reverses', p_entry_id));
  return v_id;
end $$;

create or replace function public.finance_record_balance_check(p_check_date date, p_actual_bank_satang bigint, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_sys bigint;
begin
  v_emp := public.require_role(array['owner']);
  if p_check_date is null or p_check_date > public.bkk_today() then
    raise exception 'INVALID_DATE';
  end if;
  if p_actual_bank_satang is null or abs(p_actual_bank_satang) > 100000000000 then
    raise exception 'INVALID_AMOUNT';
  end if;
  v_sys := public._finance_bank_balance(p_check_date);
  insert into public.finance_balance_checks(check_date, actual_bank_satang, system_bank_satang, note, employee_id)
  values (p_check_date, p_actual_bank_satang, v_sys, nullif(btrim(coalesce(p_note, '')), ''), v_emp);
  return jsonb_build_object('system_bank_satang', v_sys, 'actual_bank_satang', p_actual_bank_satang,
                            'difference_satang', p_actual_bank_satang - v_sys);
end $$;

-- สรุปรายเดือน (p_month = วันใดก็ได้ในเดือนนั้น)
create or replace function public.finance_summary(p_month date, p_branch uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_from date;
  v_to date;
  v_cats text[] := public._finance_expense_categories();
  v_sales jsonb;
  v_expense jsonb;
  v_other jsonb;
  v_cash jsonb;
  v_bank jsonb;
  v_checks jsonb;
begin
  perform public.require_role(array['owner']);
  if p_month is null then
    raise exception 'INVALID_RANGE';
  end if;
  v_from := date_trunc('month', p_month)::date;
  v_to := (v_from + interval '1 month')::date - 1;
  if p_branch is not null and not exists (select 1 from public.branches where id = p_branch) then
    raise exception 'BRANCH_NOT_FOUND';
  end if;

  select jsonb_build_object(
    'gross_satang', coalesce(sum(o.subtotal_satang), 0),
    'discounts_satang', coalesce(sum(o.discount_satang), 0),
    'order_count', count(*))
  into v_sales
  from public.orders o
  where o.business_date between v_from and v_to and (p_branch is null or o.branch_id = p_branch);

  v_sales := v_sales || jsonb_build_object(
    'cash_sales_satang', coalesce((select sum(p.amount_satang) from public.payments p join public.orders o on o.id = p.order_id
        where p.method = 'cash' and o.business_date between v_from and v_to and (p_branch is null or o.branch_id = p_branch)), 0),
    'transfer_sales_satang', coalesce((select sum(p.amount_satang) from public.payments p join public.orders o on o.id = p.order_id
        where p.method = 'transfer' and o.business_date between v_from and v_to and (p_branch is null or o.branch_id = p_branch)), 0),
    'cash_refunds_satang', coalesce((select sum(r.amount_satang) from public.refunds r
        where r.method = 'cash' and (r.created_at at time zone 'Asia/Bangkok')::date between v_from and v_to
          and (p_branch is null or r.branch_id = p_branch)), 0),
    'transfer_refunds_satang', coalesce((select sum(r.amount_satang) from public.refunds r
        where r.method = 'transfer' and (r.created_at at time zone 'Asia/Bangkok')::date between v_from and v_to
          and (p_branch is null or r.branch_id = p_branch)), 0));

  -- รายการเงินเข้า-ออกอื่น ๆ ทั้งหมดของเดือน (ลิ้นชัก/โอนจากกะ + บัญชีธนาคาร) จัดกลุ่มเป็น group/category
  -- net_out = เงินออกสุทธิ (รายการกลับหักออกให้แล้ว)
  create temp table _fin_flows on commit drop as
  select * from (
    select 'pos'::text as src,
           m.channel as account,
           (m.created_at at time zone 'Asia/Bangkok')::date as d,
           case
             when coalesce(o.category, m.category) = any(v_cats) then 'expense'
             when coalesce(o.category, m.category) = 'เงินลงทุน' then 'capital'
             when coalesce(o.category, m.category) = 'ฝากเข้าบัญชี' then 'deposit'
             when coalesce(o.category, m.category) = 'เงินเจ้าของ' then 'owner'
             else 'unclassified'
           end as grp,
           coalesce(o.category, m.category) as category,
           case when m.direction = 'out' then m.amount_satang::bigint else -m.amount_satang::bigint end as net_out
      from public.cash_movements m
      left join public.cash_movements o on o.id = m.reverses_id
     where (m.created_at at time zone 'Asia/Bangkok')::date between v_from and v_to
       and (p_branch is null or m.branch_id = p_branch)
    union all
    select 'bank', 'bank', e.entry_date,
           case e.kind
             when 'expense' then 'expense' when 'capital' then 'capital' when 'deposit' then 'deposit'
             when 'owner_in' then 'owner' when 'owner_out' then 'owner'
             when 'other_in' then 'other' when 'other_out' then 'other'
             when 'pending' then 'pending' when 'adjustment' then 'adjustment' else 'opening' end,
           e.category,
           case when e.direction = 'out' then e.amount_satang::bigint else -e.amount_satang::bigint end
      from public.finance_entries e
     where e.entry_date between v_from and v_to
       and (p_branch is null or e.branch_id = p_branch)
  ) f where f.grp <> 'opening';

  select coalesce(jsonb_agg(jsonb_build_object('category', c.category, 'amount_satang', c.amt) order by c.amt desc), '[]'::jsonb)
    into v_expense
    from (select category, sum(net_out) as amt from _fin_flows where grp = 'expense' group by category) c
   where c.amt <> 0;

  select jsonb_build_object(
    'expense_total_satang',  coalesce((select sum(net_out) from _fin_flows where grp = 'expense'), 0),
    'capital_satang',        coalesce((select sum(net_out) from _fin_flows where grp = 'capital'), 0),
    'owner_net_in_satang',   coalesce((select -sum(net_out) from _fin_flows where grp = 'owner'), 0),
    'deposit_satang',        coalesce((select sum(net_out) from _fin_flows where grp = 'deposit' and src = 'pos'), 0),
    'other_net_in_satang',   coalesce((select -sum(net_out) from _fin_flows where grp = 'other'), 0),
    'unclassified_satang',   coalesce((select sum(net_out) from _fin_flows where grp = 'unclassified'), 0),
    'unclassified_count',    (select count(*) from _fin_flows where grp = 'unclassified'),
    'pending_satang',        coalesce((select sum(net_out) from _fin_flows where grp in ('pending','adjustment')), 0),
    'pending_count',         (select count(*) from _fin_flows where grp in ('pending','adjustment')))
  into v_other;

  -- เงินสด: ยอดขายเงินสด − คืนเงินสด + เงินเข้าเงินสด − เงินออกเงินสด (ไม่รวมเงินทอน/ยอดตั้งต้นของกะ)
  select jsonb_build_object(
    'sales_satang', (v_sales->>'cash_sales_satang')::bigint,
    'refunds_satang', (v_sales->>'cash_refunds_satang')::bigint,
    'movements_net_out_satang', coalesce((select sum(net_out) from _fin_flows where account = 'cash'), 0))
  into v_cash;

  if p_branch is null then
    select jsonb_build_object(
      'opening_satang', public._finance_bank_balance(v_from - 1),
      'closing_satang', public._finance_bank_balance(v_to),
      'transfer_sales_satang', (v_sales->>'transfer_sales_satang')::bigint,
      'transfer_refunds_satang', (v_sales->>'transfer_refunds_satang')::bigint,
      'other_net_out_satang', coalesce((select sum(net_out) from _fin_flows where account in ('transfer','bank')), 0))
    into v_bank;
    select coalesce(jsonb_agg(jsonb_build_object('check_date', k.check_date, 'actual_bank_satang', k.actual_bank_satang,
             'system_bank_satang', k.system_bank_satang, 'note', k.note, 'created_at', k.created_at) order by k.created_at desc), '[]'::jsonb)
      into v_checks from public.finance_balance_checks k where k.check_date between v_from and v_to;
  else
    v_bank := null;
    v_checks := '[]'::jsonb;
  end if;

  drop table _fin_flows;

  return jsonb_build_object(
    'from', v_from, 'to', v_to,
    'sales', v_sales,
    'expenses_by_category', v_expense,
    'other', v_other,
    'cash', v_cash,
    'bank', v_bank,
    'balance_checks', v_checks);
end $$;

grant execute on function public.finance_add_entry(uuid, date, text, text, text, integer, text, uuid) to authenticated;
grant execute on function public.finance_reverse_entry(uuid, uuid, text) to authenticated;
grant execute on function public.finance_record_balance_check(date, bigint, text) to authenticated;
grant execute on function public.finance_summary(date, uuid) to authenticated;
revoke execute on function
  public.finance_add_entry(uuid, date, text, text, text, integer, text, uuid),
  public.finance_reverse_entry(uuid, uuid, text),
  public.finance_record_balance_check(date, bigint, text),
  public.finance_summary(date, uuid)
  from public, anon;
revoke execute on function public._finance_bank_balance(date), public._finance_expense_categories()
  from public, anon, authenticated;

commit;
