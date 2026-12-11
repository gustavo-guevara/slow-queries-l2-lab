#!/usr/bin/env bash
# INC-02: a new dashboard version fetches the customer name with one query per order (N+1).
S="$(cd "$(dirname "$0")/../scripts" && pwd)"
echo "[INC-02] Deploying dashboard v2..."
bash "$S/config.sh" set dashboard.mode loop >/dev/null
bash "$S/topq.sh" reset >/dev/null
echo "[INC-02] Simulating back-office users opening the dashboard..."
bash "$S/bench.sh" dashboard 30 4
cat <<'MSG'

TICKET P3: "The back-office dashboard got slower after v2. The DBA also says
            the database is receiving a huge number of tiny queries."

Your job: prove where the extra queries come from (no single query is slow!),
explain it to the developer, and verify their fix.  Start with: bash scripts/topq.sh calls
MSG
