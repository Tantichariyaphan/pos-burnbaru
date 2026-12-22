-- 0015: เจ้าของ/ผู้จัดการคืนเงินโดยไม่ต้องเลือกกะ
--  * เดิม: หลายสาขาเปิดกะพร้อมกัน → คืนเงินขึ้น SHIFT_REQUIRED ทั้งที่หน้าจอไม่มีให้เลือกกะ
--  * ใหม่: ใช้กะเดิมของออเดอร์ (ถ้ายังเปิด) หรือกะที่เปิดอยู่ของสาขาเดียวกับออเดอร์; คืนเงินโอนไม่มีกะก็คืนได้
begin;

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
  v_pick uuid;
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

  -- ไม่ระบุกะ: ใช้กะเดิมของออเดอร์ถ้ายังเปิดอยู่ ไม่งั้นกะที่เปิดอยู่ของ "สาขาเดียวกับออเดอร์" (เจ้าของหลายสาขาไม่ต้องเลือกเอง)
  v_pick := p_shift_id;
  if v_pick is null then
    select s.id into v_pick from public.shifts s
     where s.status = 'open' and s.branch_id = v_order.branch_id
     order by (s.id = v_order.shift_id) desc, s.opened_at desc limit 1;
  end if;
  v_shift := public.resolve_open_shift(v_pick, case when p_method = 'cash' then 'update' else 'share' end);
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

commit;
