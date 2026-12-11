#!/usr/bin/env bash
# INC-01: a release migration dropped idx_orders_customer_id.
# Symptom: "My orders" page (GET /customers/{id}/orders) is slow for every customer.
S="$(cd "$(dirname "$0")/../scripts" && pwd)"
cd /tmp
echo "[INC-01] Applying release 4.2 database migration..."
sudo -u postgres psql -d orders_lab -qc "DROP INDEX IF EXISTS idx_orders_customer_id;"
bash "$S/topq.sh" reset >/dev/null
echo "[INC-01] Simulating customer traffic on the 'My orders' page..."
bash "$S/bench.sh" customer 60 6
cat <<'MSG'

TICKET P2: "Since last night's release, the 'My orders' page takes seconds to load.
            All customers affected. No errors, just slow."

Your job: find WHICH query is slow, PROVE why, fix it without locking the table,
and show before/after numbers.  Start with: bash scripts/topq.sh
MSG
