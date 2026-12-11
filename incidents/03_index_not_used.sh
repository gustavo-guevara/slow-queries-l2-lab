#!/usr/bin/env bash
# INC-03: indexes exist, but the queries are written so PostgreSQL cannot use them.
#   a) a developer "fixed" email search by creating a plain index on email,
#      while the query filters on lower(email)
#   b) the daily sales query wraps the indexed column in date(created_at)
S="$(cd "$(dirname "$0")/../scripts" && pwd)"
cd /tmp
echo "[INC-03] Applying index change CHG-1187 and deploying sales report v3..."
sudo -u postgres psql -d orders_lab -qc "DROP INDEX IF EXISTS idx_customers_lower_email;"
sudo -u postgres psql -d orders_lab -qc "CREATE INDEX IF NOT EXISTS idx_customers_email ON customers (email);"
bash "$S/config.sh" set byday.mode function >/dev/null
bash "$S/topq.sh" reset >/dev/null
echo "[INC-03] Simulating support agents and the sales team..."
bash "$S/bench.sh" email 40 4
bash "$S/bench.sh" day 40 4
cat <<'MSG'

TICKET P3: "Customer search by email and the daily sales screen are slow.
            The developer says: 'impossible, both columns have an index'."

Your job: prove the indexes are NOT being used and explain why.
Start with: bash scripts/status.sh   then   bash scripts/explain.sh email
MSG
