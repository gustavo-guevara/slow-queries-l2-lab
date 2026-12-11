#!/usr/bin/env bash
# EXPLAIN (ANALYZE, BUFFERS) for the same queries the app runs.
#   bash scripts/explain.sh customer   [customer_id]   (default 12345)
#   bash scripts/explain.sh email      [email]         (default USER300@EXAMPLE.COM)
#   bash scripts/explain.sh day        [YYYY-MM-DD]    (default 10 days ago)
#   bash scripts/explain.sh day-range  [YYYY-MM-DD]
#   bash scripts/explain.sh dashboard
#   bash scripts/explain.sh sql "SELECT ..."           (any query)
# Note: ANALYZE really runs the query. Fine for SELECTs; never use it on an UPDATE/DELETE in prod.
cd /tmp
case "${1:-}" in
  customer)  Q="SELECT id, status, total, created_at FROM orders WHERE customer_id = ${2:-12345} ORDER BY created_at DESC LIMIT 20" ;;
  email)     Q="SELECT id, name, email, city FROM customers WHERE lower(email) = lower('${2:-USER300@EXAMPLE.COM}')" ;;
  day)       D="${2:-$(date -d '-10 days' +%F)}"
             Q="SELECT count(*), sum(total) FROM orders WHERE date(created_at) = '$D'" ;;
  day-range) D="${2:-$(date -d '-10 days' +%F)}"
             Q="SELECT count(*), sum(total) FROM orders WHERE created_at >= '$D' AND created_at < date '$D' + 1" ;;
  dashboard) Q="SELECT o.id, c.name, o.total FROM orders o JOIN customers c ON c.id = o.customer_id ORDER BY o.created_at DESC LIMIT 500" ;;
  sql)       Q="$2" ;;
  *) sed -n '2,10p' "$0"; exit 1 ;;
esac
echo "Query: $Q"
echo
sudo -u postgres psql -P pager=off -d orders_lab -c "EXPLAIN (ANALYZE, BUFFERS) $Q"
