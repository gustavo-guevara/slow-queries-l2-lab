#!/usr/bin/env bash
# Top queries from pg_stat_statements for orders_lab.
#   bash scripts/topq.sh          -> top 8 by total time
#   bash scripts/topq.sh calls    -> top 8 by number of calls (N+1 hunting)
#   bash scripts/topq.sh reset    -> clear the statistics
cd /tmp
case "${1:-time}" in
  reset)
    sudo -u postgres psql -d orders_lab -qtAc "SELECT pg_stat_statements_reset();" >/dev/null
    echo "pg_stat_statements reset." ; exit 0 ;;
  calls) ORDER="calls DESC" ;;
  *)     ORDER="total_exec_time DESC" ;;
esac
sudo -u postgres psql -P pager=off -d orders_lab -c "
SELECT calls,
       round(total_exec_time::numeric, 1)  AS total_ms,
       round(mean_exec_time::numeric, 2)   AS mean_ms,
       rows,
       shared_blks_hit + shared_blks_read  AS blocks,
       left(regexp_replace(query, '\s+', ' ', 'g'), 75) AS query
FROM pg_stat_statements
WHERE dbid = (SELECT oid FROM pg_database WHERE datname = 'orders_lab')
  AND query NOT ILIKE '%pg_stat_statements%'
  AND query NOT ILIKE 'EXPLAIN%'
ORDER BY $ORDER
LIMIT 8;"
