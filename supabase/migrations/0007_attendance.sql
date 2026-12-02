-- =====================================================================
-- 0007: ลงเวลาเข้า-ออกงาน (พร้อมรูปถ่าย)
--
--  * เพิ่มอย่างเดียว: ไม่แก้ตาราง/ฟังก์ชันการเงินเดิม ยกเว้น open_shift (เพิ่มเงื่อนไข "ต้องลงเวลาเข้างานก่อน"
--    ซึ่ง "ปิดอยู่เป็นค่าเริ่มต้น" — settings.require_clock_in = false → พฤติกรรมเดิมทุกอย่าง)
--  * attendance_events เป็นประวัติที่แก้/ลบไม่ได้ (เหมือนข้อมูลการเงิน) — ลืมกดออกงานแก้ด้วยรายการแก้ไขของผู้จัดการ
--  * รูปถ่ายอยู่ใน Storage (private) ตาราง attendance_photos เก็บแค่ path; ลบรูปเก่า 7 วันโดยงาน cron
--    (ตาราง events ไม่เปลี่ยน — เหลือเวลาไว้ตลอด)
-- =====================================================================
begin;

alter table public.settings add column require_clock_in boolean not null default false;

create table public.attendance_events (
  id                uuid primary key default gen_random_uuid(),
  employee_id       uuid not null references public.employees(id) on delete restrict,
  branch_id         uuid not null references public.branches(id) on delete restrict,
  kind              text not null check (kind in ('in', 'out')),
  at                timestamptz not null default now(),
  created_by        uuid not null references public.employees(id) on delete restrict,
  correction_reason text check (correction_reason is null or length(btrim(correction_reason)) > 0),
  created_at        timestamptz not null default now(),
  check ((created_by = employee_id) = (correction_reason is null))
);
create index attendance_events_emp_idx on public.attendance_events(employee_id, at desc);
create index attendance_events_branch_idx on public.attendance_events(branch_id, at desc);
create trigger attendance_events_immutable before update or delete on public.attendance_events
  for each row execute function public.forbid_modify();

create table public.attendance_photos (
  event_id    uuid primary key references public.attendance_events(id) on delete restrict,
  path        text not null,
  deleted_at  timestamptz
);

alter table public.attendance_events enable row level security;
alter table public.attendance_photos enable row level security;

create policy attendance_events_select on public.attendance_events for select to authenticated
  using (employee_id = auth.uid()
         or public.has_role(array['owner'])
         or (public.has_role(array['manager']) and branch_id = public.auth_branch_id()));
-- path ของรูปเปิดให้เฉพาะผู้จัดการ/เจ้าของ (พนักงานดูรูปของตัวเองผ่านแอปไม่ได้)
create policy attendance_photos_select on public.attendance_photos for select to authenticated
  using (public.has_role(array['owner'])
         or (public.has_role(array['manager'])
             and exists (select 1 from public.attendance_events e
                          where e.id = attendance_photos.event_id and e.branch_id = public.auth_branch_id())));

revoke all on public.attendance_events, public.attendance_photos from anon;
revoke insert, update, delete, truncate on public.attendance_events, public.attendance_photos from authenticated;

-- ---------- สถานะล่าสุดของพนักงาน ----------
create or replace function public._attendance_last(p_emp uuid) returns public.attendance_events
language sql stable security definer set search_path = public as $$
  select * from public.attendance_events where employee_id = p_emp order by at desc, created_at desc limit 1
$$;

-- เข้างานอยู่ไหม (ใช้กับ open_shift): เหตุการณ์ล่าสุดเป็น 'in'
create or replace function public._is_clocked_in(p_emp uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select kind = 'in' from public._attendance_last(p_emp) l where l.id is not null), false)
$$;

-- ---------- ลงเวลา (เรียกในนามพนักงานเอง) ----------
create or replace function public.clock_punch(p_kind text, p_photo_path text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_emp public.employees;
  v_last public.attendance_events;
  v_id uuid;
  v_at timestamptz;
begin
  perform public.require_role(array['manager', 'cashier']);
  if p_kind is null or p_kind not in ('in', 'out') then
    raise exception 'INVALID_INPUT: kind';
  end if;
  if p_photo_path is null or length(btrim(p_photo_path)) = 0 then
    raise exception 'PHOTO_REQUIRED';
  end if;

  -- ล็อกแถวพนักงาน กันกดซ้ำพร้อมกันจนเข้า/ออกซ้อนกัน
  select * into v_emp from public.employees where id = auth.uid() and active for update;
  if v_emp.branch_id is null then
    raise exception 'BRANCH_REQUIRED';
  end if;

  v_last := public._attendance_last(v_emp.id);
  if p_kind = 'in' and v_last.id is not null and v_last.kind = 'in' then
    raise exception 'ALREADY_CLOCKED_IN';
  end if;
  if p_kind = 'out' and (v_last.id is null or v_last.kind = 'out') then
    raise exception 'NOT_CLOCKED_IN';
  end if;
  -- ออกงานทั้งที่ยังเปิดกะค้างอยู่ไม่ได้ (ปิดกะก่อน)
  if p_kind = 'out' and exists (select 1 from public.shifts where opened_by = v_emp.id and status = 'open') then
    raise exception 'EMPLOYEE_HAS_OPEN_SHIFT';
  end if;

  v_at := now();
  insert into public.attendance_events(employee_id, branch_id, kind, at, created_by)
  values (v_emp.id, v_emp.branch_id, p_kind, v_at, v_emp.id)
  returning id into v_id;
  insert into public.attendance_photos(event_id, path) values (v_id, btrim(p_photo_path));

  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_emp.id, 'clock_' || p_kind, 'attendance_events', v_id::text, jsonb_build_object('branch_id', v_emp.branch_id));
  return jsonb_build_object('event_id', v_id, 'kind', p_kind, 'at', v_at);
end $$;

-- ---------- ผู้จัดการ/เจ้าของเพิ่มรายการแก้ไข (เช่น ลืมกดออกงาน) ----------
create or replace function public.add_attendance_correction(p_employee uuid, p_kind text, p_at timestamptz, p_reason text)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_by uuid;
  v_emp public.employees;
  v_last public.attendance_events;
  v_id uuid;
begin
  v_by := public.require_role(array['owner', 'manager']);
  if p_reason is null or length(btrim(p_reason)) = 0 then
    raise exception 'REASON_REQUIRED';
  end if;
  if p_kind is null or p_kind not in ('in', 'out') then
    raise exception 'INVALID_INPUT: kind';
  end if;
  if p_employee = v_by then
    raise exception 'FORBIDDEN';   -- แก้เวลาของตัวเองไม่ได้
  end if;
  select * into v_emp from public.employees where id = p_employee for update;
  if not found or v_emp.role = 'owner' or v_emp.branch_id is null then
    raise exception 'FORBIDDEN';
  end if;
  perform public._assert_branch(v_emp.branch_id);
  if p_at is null or p_at > now() then
    raise exception 'INVALID_INPUT: at';
  end if;
  v_last := public._attendance_last(p_employee);
  -- เพิ่มต่อท้ายเท่านั้น เพื่อให้ลำดับเข้า/ออกสลับกันเสมอ
  if v_last.id is not null and p_at < v_last.at then
    raise exception 'INVALID_INPUT: at';
  end if;
  if (v_last.id is null and p_kind = 'out') or (v_last.id is not null and v_last.kind = p_kind) then
    raise exception 'INVALID_INPUT: kind';
  end if;
  insert into public.attendance_events(employee_id, branch_id, kind, at, created_by, correction_reason)
  values (p_employee, v_emp.branch_id, p_kind, p_at, v_by, btrim(p_reason))
  returning id into v_id;
  insert into public.audit_logs(actor_id, action, entity, entity_id, details)
  values (v_by, 'attendance_correction', 'attendance_events', v_id::text,
          jsonb_build_object('employee_id', p_employee, 'kind', p_kind, 'at', p_at, 'reason', btrim(p_reason)));
  return v_id;
end $$;

-- ---------- ข้อมูลของตัวเอง: สถานะ + เวลาเข้างานเดือนนี้ ----------
create or replace function public.my_attendance() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_emp public.employees;
  v_start timestamptz := date_trunc('month', now() at time zone 'Asia/Bangkok') at time zone 'Asia/Bangkok';
  v_last public.attendance_events;
begin
  perform public.require_role(null);
  select * into v_emp from public.employees where id = auth.uid();
  v_last := public._attendance_last(v_emp.id);
  return jsonb_build_object(
    'name', v_emp.name,
    'role', v_emp.role,
    'can_clock', v_emp.role in ('manager', 'cashier') and v_emp.branch_id is not null,
    'status', case when v_last.id is not null and v_last.kind = 'in' then 'in' else 'out' end,
    'since', case when v_last.id is not null then v_last.at end,
    'sessions', coalesce((
      with ev as (
        select kind, at, row_number() over (order by at, created_at) rn
          from public.attendance_events where employee_id = v_emp.id and at >= v_start
      )
      select jsonb_agg(jsonb_build_object('in', i.at, 'out', o.at,
                                          'seconds', case when o.at is not null then extract(epoch from o.at - i.at)::bigint end)
                       order by i.at desc)
        from ev i left join ev o on o.rn = i.rn + 1 and o.kind = 'out'
       where i.kind = 'in'), '[]'::jsonb),
    'total_seconds', coalesce((
      with ev as (
        select kind, at, row_number() over (order by at, created_at) rn
          from public.attendance_events where employee_id = v_emp.id and at >= v_start
      )
      select sum(extract(epoch from o.at - i.at))::bigint
        from ev i join ev o on o.rn = i.rn + 1 and o.kind = 'out' where i.kind = 'in'), 0)
  );
end $$;

-- ---------- รายงานสำหรับผู้จัดการ/เจ้าของ ----------
create or replace function public.attendance_report(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_ids uuid[];
  v_a timestamptz;
  v_b timestamptz;
begin
  perform public.require_role(array['owner', 'manager']);
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'INVALID_RANGE';
  end if;
  if p_branch is not null then
    perform public._assert_branch(p_branch);
    v_ids := array[p_branch];
  else
    v_ids := array(select b.id from public.branches b where public.can_access_branch(b.id));
  end if;
  v_a := p_from::timestamp at time zone 'Asia/Bangkok';
  v_b := (p_to + 1)::timestamp at time zone 'Asia/Bangkok';

  return jsonb_build_object('from', p_from, 'to', p_to, 'employees', coalesce((
    select jsonb_agg(x order by x->>'name') from (
      select jsonb_build_object(
        'employee_id', e.id, 'name', e.name, 'branch_id', e.branch_id,
        'total_seconds', coalesce((
          with ev as (select kind, at, row_number() over (order by at, created_at) rn
                        from public.attendance_events where employee_id = e.id and at >= v_a and at < v_b)
          select sum(extract(epoch from o.at - i.at))::bigint
            from ev i join ev o on o.rn = i.rn + 1 and o.kind = 'out' where i.kind = 'in'), 0),
        'events', coalesce((
          select jsonb_agg(jsonb_build_object(
                   'id', ev.id, 'kind', ev.kind, 'at', ev.at, 'correction_reason', ev.correction_reason,
                   'photo_path', case when ph.deleted_at is null then ph.path end,
                   'photo_deleted', ph.deleted_at is not null) order by ev.at)
            from public.attendance_events ev left join public.attendance_photos ph on ph.event_id = ev.id
           where ev.employee_id = e.id and ev.at >= v_a and ev.at < v_b), '[]'::jsonb)
      ) as x
      from public.employees e
      where e.role <> 'owner' and e.branch_id = any(v_ids)
        and exists (select 1 from public.attendance_events ev where ev.employee_id = e.id and ev.at >= v_a and ev.at < v_b)
    ) q), '[]'::jsonb));
end $$;

-- ---------- ลบรูปเก่า (เรียกด้วย service-role จากงาน cron เท่านั้น) ----------
create or replace function public.attendance_photos_due(p_days integer default 7) returns table(event_id uuid, path text)
language sql stable security definer set search_path = public as $$
  select p.event_id, p.path
    from public.attendance_photos p join public.attendance_events e on e.id = p.event_id
   where p.deleted_at is null and e.at < now() - make_interval(days => p_days)
   limit 500
$$;

create or replace function public.attendance_photos_mark_deleted(p_ids uuid[]) returns integer
language plpgsql security definer set search_path = public as $$
declare v_n integer;
begin
  update public.attendance_photos set deleted_at = now() where event_id = any(p_ids) and deleted_at is null;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- ---------- เปิดกะต้องลงเวลาเข้างานก่อน (เมื่อเจ้าของเปิดใช้) ----------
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
  -- เจ้าของยกเว้น; ผู้จัดการ/แคชเชียร์ต้องเข้างานอยู่ (เมื่อเปิดใช้เงื่อนไข)
  if public.auth_role() <> 'owner'
     and coalesce((select require_clock_in from public.settings), false)
     and not public._is_clocked_in(v_emp) then
    raise exception 'NOT_CLOCKED_IN';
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

-- ---------- สิทธิ์ ----------
grant execute on function public.clock_punch(text, text)                                   to authenticated;
grant execute on function public.add_attendance_correction(uuid, text, timestamptz, text)  to authenticated;
grant execute on function public.my_attendance()                                           to authenticated;
grant execute on function public.attendance_report(date, date, uuid)                       to authenticated;
revoke execute on function
  public.clock_punch(text, text), public.add_attendance_correction(uuid, text, timestamptz, text),
  public.my_attendance(), public.attendance_report(date, date, uuid)
  from public, anon;
revoke execute on function
  public._attendance_last(uuid), public._is_clocked_in(uuid)
  from public, anon, authenticated;
revoke execute on function public.attendance_photos_due(integer), public.attendance_photos_mark_deleted(uuid[])
  from public, anon, authenticated;
grant execute on function public.attendance_photos_due(integer), public.attendance_photos_mark_deleted(uuid[]) to service_role;

commit;
