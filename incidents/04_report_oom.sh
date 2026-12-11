#!/usr/bin/env bash
# INC-04: the CSV export loads all 2M orders into the JVM heap (128 MB) -> OutOfMemoryError.
S="$(cd "$(dirname "$0")/../scripts" && pwd)"
echo "[INC-04] Deploying the new CSV export (v1.3)..."
bash "$S/config.sh" set report.mode list >/dev/null
RESTARTS_BEFORE="$(systemctl show -p NRestarts --value orders-api)"
echo "[INC-04] Customers browsing for 15s while finance runs the monthly export..."
# Customer traffic for 15 s (long enough to cover the crash and the restart).
(
  ok=0; fail=0; end=$((SECONDS + 15))
  while (( SECONDS < end )); do
    code=$(curl -s -o /dev/null -m 2 -w "%{http_code}" "http://localhost:8095/customers/$(( RANDOM * 15 + 1 ))/orders")
    if [[ "$code" == "200" ]]; then ok=$((ok+1)); else fail=$((fail+1)); fi
    sleep 0.1
  done
  echo "[INC-04] Customer traffic: $((ok+fail)) requests, $ok OK, $fail failed (000 = no answer)"
) &
TRAFFIC=$!
sleep 1
curl -s -o /dev/null -m 120 -w "[INC-04] Export: HTTP %{http_code}, %{size_download} bytes, %{time_total}s\n" \
     http://localhost:8095/reports/orders.csv
wait $TRAFFIC
echo "[INC-04] systemd automatic restarts: before=$RESTARTS_BEFORE now=$(systemctl show -p NRestarts --value orders-api)"
cat <<'MSG'

TICKET P2: "Finance can't download the monthly orders export (it fails every time).
            Customers also reported errors on the website at the same moment."

Your job: find out why the app died, collect the evidence (log, gc.log, heap dump),
and verify the fix.  Start with: bash scripts/status.sh
MSG
