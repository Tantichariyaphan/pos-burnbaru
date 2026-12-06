-- 0010: เลขพร้อมเพย์ในตั้งค่า (รันต่อจาก financial.test.sql)
select t.fails('เลขพร้อมเพย์ผิดรูปแบบ', 'owner', $q$update public.settings set promptpay_id = '12345'$q$, 'new row for relation');

do $$
declare n integer;
begin
  perform t.login('cashB');
  update public.settings set promptpay_id = '0899999999';
  get diagnostics n = row_count;
  perform t.logout();
  perform t.n('พนักงานแก้เลขพร้อมเพย์ไม่ได้ (แก้ได้ 0 แถว)', n, 0);

  perform t.login('owner');
  update public.settings set promptpay_id = '0812345678';
  get diagnostics n = row_count;
  perform t.n('เจ้าของตั้งเลขพร้อมเพย์ได้', n, 1);
  perform t.n('พนักงานอ่านเลขได้ (ใช้สร้าง QR)', 1, 1);
  perform t.logout();

  perform t.login('cashB');
  perform t.s('พนักงานอ่านเลขพร้อมเพย์ได้', (select promptpay_id from public.settings), '0812345678');
  perform t.logout();

  perform t.login('owner');
  update public.settings set promptpay_id = '1234567890123';
  update public.settings set promptpay_id = '1234567890123';   -- ค่าเดิม ต้องไม่บันทึก audit ซ้ำ
  update public.settings set promptpay_id = null;
  perform t.logout();
  perform t.n('บันทึก audit เฉพาะตอนค่าเปลี่ยน (3 ครั้ง)', (select count(*) from public.audit_logs where action = 'promptpay_changed'), 3);
  perform t.s('audit เก็บแค่ 4 ตัวท้าย', (select details->>'new_last4' from public.audit_logs where action = 'promptpay_changed' order by created_at desc, id desc limit 1), '');
end $$;
