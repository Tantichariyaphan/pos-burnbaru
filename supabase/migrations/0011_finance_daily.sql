-- 0011: รายงานรายรับ-รายจ่ายรายวัน (เจ้าของเท่านั้น)
--  คืน jsonb array ต่อวันของเดือน: ยอดขายสุทธิ, ขายเงินสด/โอน, รายจ่าย (หมวดค่าใช้จ่ายเท่านั้น), เงินลงทุน
--  นิยามเดียวกับ finance_summary(): รายการเงินสดออกจากกะจัดหมวดตามชื่อเหตุผล, รายการกลับรายการตามหมวดของรายการเดิม
begin;

create or replace function public.finance_daily(p_month date, p_branch uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_from date;
  v_to date;
  v_cats text[] := public._finance_expense_categories();
  v_rows jsonb;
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

  with days as (select d::date as d from generate_series(v_from, v_to, interval '1 day') d),
  ord as (
    select o.business_date as d, sum(o.subtotal_satang - o.discount_satang)::bigint as net
      from public.orders o where o.business_date between v_from and v_to and (p_branch is null or o.branch_id = p_branch) group by 1),
  pay as (
    select o.business_date as d,
           sum(p.amount_satang) filter (where p.method = 'cash')::bigint as cash,
           sum(p.amount_satang) filter (where p.method = 'transfer')::bigint as transfer
      from public.payments p join public.orders o on o.id = p.order_id
     where o.business_date between v_from and v_to and (p_branch is null or o.branch_id = p_branch) group by 1),
  ref as (
    select (r.created_at at time zone 'Asia/Bangkok')::date as d, sum(r.amount_satang)::bigint as amt
      from public.refunds r
     where (r.created_at at time zone 'Asia/Bangkok')::date between v_from and v_to and (p_branch is null or r.branch_id = p_branch) group by 1),
  flows as (
    select (m.created_at at time zone 'Asia/Bangkok')::date as d,
           case when coalesce(o.category, m.category) = any(v_cats) then 'expense'
                when coalesce(o.category, m.category) = 'เงินลงทุน' then 'capital' else 'other' end as grp,
           case when m.direction = 'out' then m.amount_satang::bigint else -m.amount_satang::bigint end as net_out
      from public.cash_movements m left join public.cash_movements o on o.id = m.reverses_id
     where (m.created_at at time zone 'Asia/Bangkok')::date between v_from and v_to and (p_branch is null or m.branch_id = p_branch)
    union all
    select e.entry_date,
           case e.kind when 'expense' then 'expense' when 'capital' then 'capital' else 'other' end,
           case when e.direction = 'out' then e.amount_satang::bigint else -e.amount_satang::bigint end
      from public.finance_entries e
     where e.entry_date between v_from and v_to and e.kind <> 'opening' and (p_branch is null or e.branch_id = p_branch)),
  fl as (
    select d, sum(net_out) filter (where grp = 'expense') as expense, sum(net_out) filter (where grp = 'capital') as capital
      from flows group by d)
  select coalesce(jsonb_agg(jsonb_build_object(
      'date', days.d,
      'net_sales_satang', coalesce(ord.net, 0) - coalesce(ref.amt, 0),
      'cash_sales_satang', coalesce(pay.cash, 0),
      'transfer_sales_satang', coalesce(pay.transfer, 0),
      'expense_satang', coalesce(fl.expense, 0),
      'capital_satang', coalesce(fl.capital, 0)) order by days.d), '[]'::jsonb)
    into v_rows
    from days left join ord on ord.d = days.d left join pay on pay.d = days.d left join ref on ref.d = days.d left join fl on fl.d = days.d;
  return v_rows;
end $$;

grant execute on function public.finance_daily(date, uuid) to authenticated;
revoke execute on function public.finance_daily(date, uuid) from public, anon;

commit;
