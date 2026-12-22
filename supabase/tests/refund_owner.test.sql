-- 0015: เจ้าของคืนเงินเมื่อหลายสาขาเปิดกะพร้อมกัน (รันต่อจาก financial.test.sql)
do $$
declare shA uuid; shB uuid; o uuid; r1 uuid; r2 uuid; r record;
begin
  for r in select id from public.shifts where status = 'open' loop
    perform t.login('owner'); perform public.close_shift(r.id, (public.compute_shift_summary(r.id)->>'expected_cash_satang')::integer); perform t.logout();
  end loop;
  update public.settings set require_clock_in = false, sales_enabled = true, variance_tolerance_satang = 0;
  perform t.login('cashier'); shA := public.open_shift(t.id('regA'), 50000); perform t.logout();
  perform t.login('cashB');   shB := public.open_shift(t.id('regB'), 30000);
  o := public.checkout_order(gen_random_uuid(), shB, jsonb_build_array(t.item('Original', 1)), null, 'transfer', 5900, null, null, null, null);
  perform t.logout();
  perform t.login('owner');
  r1 := public.refund_order(gen_random_uuid(), o, 1000, 'transfer', 'ทดสอบ');
  perform t.n('คืนเงินโอนลงกะสาขาเดียวกับออเดอร์', (select count(*) from public.refunds where id = r1 and shift_id = shB), 1);
  perform t.logout();
  perform t.login('cashB');
  perform public.checkout_order(gen_random_uuid(), shB, jsonb_build_array(t.item('Original', 1)), null, 'cash', 1000000, null, null, null, null);
  perform t.logout();
  perform t.login('owner');
  r2 := public.refund_order(gen_random_uuid(), o, 500, 'cash', 'ทดสอบคืนเงินสด');
  perform t.n('คืนเงินสดหักจากกะสาขาเดียวกับออเดอร์', (select count(*) from public.refunds where id = r2 and shift_id = shB), 1);
  perform t.logout();
  perform t.login('cashier'); perform public.close_shift(shA, (public.compute_shift_summary(shA)->>'expected_cash_satang')::integer); perform t.logout();
  perform t.login('cashB');   perform public.close_shift(shB, (public.compute_shift_summary(shB)->>'expected_cash_satang')::integer); perform t.logout();
end $$;
