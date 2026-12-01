#!/usr/bin/env bash
# การแข่งกันของคำขอพร้อมกัน (ต้องรันหลัง branches.test.sql ซึ่งทิ้งสาขา/ผู้ใช้/ส่วนลดทดสอบไว้)
#  A) รหัสอนุมัติส่วนลดรหัสเดียว ใช้พร้อมกัน 6 ออเดอร์ (key ต่างกัน) → สำเร็จ 1, ที่เหลือ APPROVAL_INVALID
#  B) 2 สาขาขายพร้อมกันสาขาละ 8 ออเดอร์ → เลขที่ออเดอร์ไม่ซ้ำและต่อเนื่องในแต่ละสาขา
#  C) ปิดกะเดียวกันพร้อมกัน 4 ครั้ง → สำเร็จ 1, คิวตรวจผลต่าง 1 แถว
set -euo pipefail
URL="$1"
PSQL=(psql "$URL" -X -q -t -A -v ON_ERROR_STOP=1)
OUT=$(mktemp -d)
fail() { echo "❌ $1"; cat "$OUT"/*.err 2>/dev/null | head -5; exit 1; }
as() { # as <employee-id> <sql...>  (ทรานแซกชันเดียว ในนามพนักงานนั้น)
  local who="$1"; shift
  "${PSQL[@]}" -c "begin; select set_config('request.jwt.claim.sub', '$who', true); set local role authenticated; $*; commit;"
}
emp() { "${PSQL[@]}" -c "select id from public.employees where email = '$1'"; }

"${PSQL[@]}" -c "update public.settings set sales_enabled = true, variance_tolerance_satang = 0;" >/dev/null
CASH_A=$(emp cashier@cafe.test); CASH_B=$(emp cash2@cafe.test); MGR_B=$(emp mgr2@cafe.test)
REG_A=$("${PSQL[@]}" -c "select id from public.registers where name = 'POS 1'")
REG_B=$("${PSQL[@]}" -c "select r.id from public.registers r join public.branches b on b.id = r.branch_id where b.code = 'BKK2' limit 1")
PROD=$("${PSQL[@]}" -c "select p.id from public.products p join public.categories c on c.id = p.category_id where p.name = 'Original' and c.name = 'Basque Burnt Cheesecake'")
DISC=$("${PSQL[@]}" -c "select id from public.discounts where name = 'ลดพิเศษ 10%'")
"${PSQL[@]}" -c "update public.branches set active = true where code = 'BKK2'; update public.employees set active = true where id in ('$CASH_B', '$MGR_B')" >/dev/null

SHIFT_A=$(as "$CASH_A" "select public.open_shift('$REG_A', 10000)" | grep -E '^[0-9a-f-]{36}$' | grep -v "^$CASH_A$" | head -1)
SHIFT_B=$(as "$CASH_B" "select public.open_shift('$REG_B', 10000)" | grep -E '^[0-9a-f-]{36}$' | grep -v "^$CASH_B$" | head -1)
[[ -n "$SHIFT_A" && -n "$SHIFT_B" ]] || fail "เปิดกะสองสาขาไม่สำเร็จ"
ITEMS="[{\"product_id\":\"$PROD\",\"quantity\":1}]"

# ---------- A) รหัสอนุมัติรหัสเดียว ใช้พร้อมกัน ----------
CODE=$(as "$MGR_B" "select (public.create_discount_approval('$DISC', 'concurrency test'))->>'code'" | grep -E '^[0-9]{6}$' | head -1)
[[ -n "$CODE" ]] || fail "ออกรหัสอนุมัติไม่สำเร็จ"
for i in 1 2 3 4 5 6; do
  K=$(cat /proc/sys/kernel/random/uuid)
  ( as "$CASH_B" "select public.checkout_order('$K', '$SHIFT_B', '$ITEMS'::jsonb, '$DISC', 'cash', 100000, null, null, null, '$CODE')" > "$OUT/a$i.txt" 2> "$OUT/a$i.err" || true ) &
done
wait
OK_A=$(cat "$OUT"/a*.txt | grep -E '^[0-9a-f-]{36}$' | grep -vc "^$CASH_B$" || true)
BAD=$(cat "$OUT"/a*.err | grep -c 'APPROVAL_INVALID' || true)
USED=$("${PSQL[@]}" -c "select count(*) from public.approval_codes where used_order_id is not null and branch_id = (select branch_id from public.shifts where id = '$SHIFT_B') and reason = 'concurrency test'")
echo "  A) สำเร็จ=$OK_A, APPROVAL_INVALID=$BAD, รหัสที่ถูกใช้=$USED"
[[ "$OK_A" == "1" && "$BAD" == "5" && "$USED" == "1" ]] || fail "A: รหัสอนุมัติใช้ซ้ำได้/ผลไม่ตรง"

# ---------- B) สองสาขาขายพร้อมกัน ----------
for i in 1 2 3 4 5 6 7 8; do
  ( as "$CASH_A" "select public.checkout_order(gen_random_uuid(), '$SHIFT_A', '$ITEMS'::jsonb, null, 'cash', 100000, null, null, null)" > "$OUT/b$i.txt" 2> "$OUT/b$i.err" || true ) &
  ( as "$CASH_B" "select public.checkout_order(gen_random_uuid(), '$SHIFT_B', '$ITEMS'::jsonb, null, 'cash', 100000, null, null, null)" > "$OUT/c$i.txt" 2> "$OUT/c$i.err" || true ) &
done
wait
for S in "$SHIFT_A" "$SHIFT_B"; do
  R=$("${PSQL[@]}" -c "select count(*) || ',' || count(distinct order_no) || ',' || (max(order_no) - min(order_no) + 1) from public.orders where shift_id = '$S' and business_date = public.bkk_today()")
  IFS=',' read -r N DIST SPAN <<<"$R"
  echo "  B) กะ $S: ออเดอร์=$N เลขไม่ซ้ำ=$DIST ช่วงเลข=$SPAN"
  [[ "$N" == "$DIST" && "$N" == "$SPAN" ]] || fail "B: เลขที่ออเดอร์ซ้ำ/ข้าม"
done
DUP=$("${PSQL[@]}" -c "select count(*) from (select branch_id, business_date, order_no from public.orders group by 1,2,3 having count(*) > 1) d")
[[ "$DUP" == "0" ]] || fail "B: พบเลขที่ออเดอร์ซ้ำในสาขาเดียวกัน"

# ---------- C) ปิดกะเดียวกันพร้อมกัน ----------
for i in 1 2 3 4; do
  ( as "$CASH_B" "select public.close_shift('$SHIFT_B', 123)" > "$OUT/d$i.txt" 2> "$OUT/d$i.err" || true ) &
done
wait
OK_C=$(cat "$OUT"/d*.txt | grep -c 'counted_cash_satang' || true)
NOTOPEN=$(cat "$OUT"/d*.err | grep -c 'SHIFT_NOT_OPEN' || true)
REV=$("${PSQL[@]}" -c "select count(*) from public.shift_reviews where shift_id = '$SHIFT_B'")
echo "  C) ปิดสำเร็จ=$OK_C, SHIFT_NOT_OPEN=$NOTOPEN, คิวตรวจ=$REV"
[[ "$OK_C" == "1" && "$NOTOPEN" == "3" && "$REV" == "1" ]] || fail "C: ปิดกะซ้ำได้/คิวตรวจไม่ตรง"

echo "✅ branches concurrency passed"
