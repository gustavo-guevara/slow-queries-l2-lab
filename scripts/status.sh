#!/usr/bin/env bash
# Quick health picture: service, restarts, config modes, indexes, heap dumps, last log lines.
APP=/opt/orders-api
echo "== Service"
printf "  state: %s   restarts: %s\n" "$(systemctl is-active orders-api)" "$(systemctl show -p NRestarts --value orders-api)"
printf "  health: %s\n" "$(curl -fs -m 3 http://localhost:8095/health || echo 'NO RESPONSE')"
echo "== Config ($APP/app.properties)"
grep -E '^(dashboard|byday|report)\.mode=' "$APP/app.properties" | sed 's/^/  /'
echo "== Indexes on orders / customers"
cd /tmp && sudo -u postgres psql -d orders_lab -tAc \
  "SELECT '  ' || tablename || ': ' || indexname || '  ' || substring(indexdef from 'USING .*') FROM pg_indexes WHERE tablename IN ('orders','customers') ORDER BY tablename, indexname;"
echo "== Heap dumps (/var/tmp/orders-api)"
DUMPS="$(sudo ls -lh /var/tmp/orders-api 2>/dev/null | grep hprof)"
if [[ -n "$DUMPS" ]]; then echo "$DUMPS" | sed 's/^/  /'; else echo "  none"; fi
echo "== Last 5 app log lines"
sudo journalctl -u orders-api -n 5 --no-pager -o cat | sed 's/^/  /'
