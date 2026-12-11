#!/usr/bin/env bash
# Hit one endpoint N times with C in parallel and print latency stats.
#   bash scripts/bench.sh <customer|email|day|dashboard|all> [N] [C]
# Defaults: N=40 requests, C=4 in parallel.
BASE=http://localhost:8095
TARGET="${1:-all}"; N="${2:-40}"; C="${3:-4}"

url_for() {
  local id=$(( (RANDOM * 32768 + RANDOM) % 500000 + 1 ))
  case "$1" in
    customer)  echo "$BASE/customers/$id/orders" ;;
    email)     echo "$BASE/customers/search?email=USER$id@EXAMPLE.COM" ;;
    day)       echo "$BASE/orders/by-day?date=$(date -d "-$(( RANDOM % 700 + 1 )) days" +%F)" ;;
    dashboard) echo "$BASE/dashboard/recent" ;;
  esac
}

run() {
  local name="$1" urls
  urls="$(for i in $(seq 1 "$N"); do url_for "$name"; done)"
  echo "$urls" | xargs -P "$C" -n 1 curl -s -o /dev/null -m 30 -w "%{http_code} %{time_total}\n" \
  | sort -k2 -n | awk -v name="$name" -v n="$N" -v c="$C" '
      { code[NR]=$1; t[NR]=$2*1000; sum+=$2*1000; if ($1 != "200") bad++ }
      END {
        p95 = t[int((NR * 95 + 99) / 100)]
        printf "%-10s n=%d c=%d  avg=%7.1f ms  p95=%7.1f ms  max=%7.1f ms  errors=%d\n",
               name, NR, c, sum/NR, p95, t[NR], bad+0
      }'
}

if [[ "$TARGET" == "all" ]]; then
  for e in customer email day dashboard; do run "$e"; done
else
  run "$TARGET"
fi
