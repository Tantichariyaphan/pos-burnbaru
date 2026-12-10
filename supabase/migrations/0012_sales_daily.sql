-- 0012: ยอดขายรายวันสำหรับกราฟในหน้ารายงาน (เจ้าของ/ผู้จัดการ; ผู้จัดการเห็นเฉพาะสาขาตัวเอง)
--  net = ยอดก่อนลด − ส่วนลด − คืนเงิน (คืนเงินนับตามวันที่คืน) — ผลรวมทั้งช่วงต้องเท่ากับ sales_report().summary.net_satang
begin;

create or replace function public.sales_daily(p_from date, p_to date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_ids uuid[];
  v_rows jsonb;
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

  with days as (select d::date as d from generate_series(p_from, p_to, interval '1 day') d),
  ord as (
    select o.business_date as d, count(*) as orders, sum(o.subtotal_satang)::bigint as gross, sum(o.discount_satang)::bigint as disc
      from public.orders o where o.business_date between p_from and p_to and o.branch_id = any(v_ids) group by 1),
  ref as (
    select (r.created_at at time zone 'Asia/Bangkok')::date as d, sum(r.amount_satang)::bigint as amt
      from public.refunds r
     where (r.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to and r.branch_id = any(v_ids) group by 1)
  select coalesce(jsonb_agg(jsonb_build_object(
      'date', days.d,
      'orders', coalesce(ord.orders, 0),
      'gross_satang', coalesce(ord.gross, 0),
      'discounts_satang', coalesce(ord.disc, 0),
      'refunds_satang', coalesce(ref.amt, 0),
      'net_satang', coalesce(ord.gross, 0) - coalesce(ord.disc, 0) - coalesce(ref.amt, 0)) order by days.d), '[]'::jsonb)
    into v_rows
    from days left join ord on ord.d = days.d left join ref on ref.d = days.d;
  return v_rows;
end $$;

grant execute on function public.sales_daily(date, date, uuid) to authenticated;
revoke execute on function public.sales_daily(date, date, uuid) from public, anon;

commit;
