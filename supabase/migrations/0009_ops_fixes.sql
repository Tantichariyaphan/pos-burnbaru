-- 0009: แก้การกลับรายการเงินเข้า-ออกของเจ้าของ
--  * เดิม: เจ้าของกลับรายการโดยไม่ระบุกะ → ถ้ามีหลายสาขาเปิดกะอยู่จะขึ้น SHIFT_REQUIRED (ให้เลือกสาขาทั้งที่เลือกไม่ได้)
--  * ใหม่: ใช้กะเดิมของรายการ (ถ้ายังเปิด) หรือกะที่เปิดอยู่ของสาขาเดียวกับรายการ — เจ้าของไม่ต้องเลือก
begin;

create or replace function public.reverse_cash_movement(
  p_idempotency_key uuid, p_movement_id uuid, p_reason text, p_shift_id uuid default null
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_emp uuid;
  v_orig public.cash_movements;
  v_shift public.shifts;
  v_dir text;
  v_pick uuid;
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
  -- ไม่ระบุกะ: ใช้กะเดิมของรายการถ้ายังเปิดอยู่ ไม่งั้นใช้กะที่เปิดอยู่ของ "สาขาเดียวกับรายการเดิม" (เจ้าของไม่ต้องเลือกเอง)
  v_pick := p_shift_id;
  if v_pick is null then
    select s.id into v_pick from public.shifts s
     where s.status = 'open' and s.branch_id = v_orig.branch_id
     order by (s.id = v_orig.shift_id) desc, s.opened_at desc limit 1;
  end if;
  v_shift := public.resolve_open_shift(
    v_pick, case when v_orig.channel = 'cash' and v_dir = 'out' then 'update' else 'share' end);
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

commit;
