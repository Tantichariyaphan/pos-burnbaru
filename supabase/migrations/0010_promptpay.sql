-- 0010: เลขพร้อมเพย์ของร้าน — ใช้สร้าง QR รับโอนพร้อมระบุยอดในหน้าชำระเงิน (ไม่เช็คการชำระ/ไม่เรียก API ธนาคาร)
--  * เบอร์มือถือ 10 หลัก (ขึ้นต้น 0) / เลขบัตรประชาชน-ภาษี 13 หลัก / e-Wallet 15 หลัก
--  * ทุกครั้งที่เปลี่ยนเลขปลายทางจะบันทึก audit_logs (กันการเปลี่ยนบัญชีรับเงินโดยไม่มีร่องรอย)
begin;

alter table public.settings add column promptpay_id text
  check (promptpay_id is null or promptpay_id ~ '^(0[0-9]{9}|[0-9]{13}|[0-9]{15})$');

create or replace function public.settings_promptpay_audit() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.promptpay_id is distinct from old.promptpay_id then
    insert into public.audit_logs(actor_id, action, entity, entity_id, details)
    values (auth.uid(), 'promptpay_changed', 'settings', 'settings',
            jsonb_build_object('old_last4', right(coalesce(old.promptpay_id, ''), 4),
                               'new_last4', right(coalesce(new.promptpay_id, ''), 4),
                               'cleared', new.promptpay_id is null));
  end if;
  return new;
end $$;

create trigger settings_promptpay_audit_trg after update on public.settings
  for each row execute function public.settings_promptpay_audit();

revoke execute on function public.settings_promptpay_audit() from public, anon, authenticated;

commit;
