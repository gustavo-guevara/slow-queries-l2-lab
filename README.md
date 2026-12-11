# slow-queries-l2-lab

**Level: Advanced** · L2 Production Support lab · Java 21 + PostgreSQL 16 on Ubuntu 24.04

A small Java orders API on top of PostgreSQL with **500,000 customers and 2,000,000 orders**.
Four incidents break performance in the four ways that show up most often in production:

| # | Incident | What the L2 engineer proves | Fix |
|---|----------|-----------------------------|-----|
| 01 | A release migration dropped an index | `pg_stat_statements` → `EXPLAIN ANALYZE` shows `Seq Scan`, 2M rows read to return 4 | `CREATE INDEX CONCURRENTLY` (no table lock) |
| 02 | N+1 queries in Java | No query is slow, but one runs 500× per page (`calls`) | One `JOIN` instead of a loop (dev fix) |
| 03 | Index exists but is not used | `lower(email)` and `date(created_at)` defeat plain indexes | Expression index / rewrite as a range |
| 04 | Export loads the whole table into the heap | `OutOfMemoryError`, systemd restarts, `gc.log`, heap dump | Stream with a cursor (`setFetchSize`) |

The L2 point of view: you don't rewrite the application. You **find the slow query, prove the cause with
evidence, apply the safe operational fix** (an index, a config rollback) **or hand the developer the exact
line and the measurement**, and verify before/after.

All data is synthetic (`generate_series`); no real customers.

## Layout

```
src/main/java/com/orders/OrdersApi.java   the app (each endpoint has a slow and a fixed code path)
sql/schema.sql                            tables, 2.5M synthetic rows, baseline indexes
config/app.properties                     which code path runs (stands in for a deployment)
systemd/orders-api.service                128 MB heap, ExitOnOutOfMemoryError, heap dump, gc.log
scripts/   setup, status, bench, topq (pg_stat_statements), explain, config, sql
incidents/ 01..04 + reset
RUNBOOK.md                                step-by-step diagnosis and fixes
```

## Run it

Inside an Ubuntu 24.04 VM with PostgreSQL 16, Java 21 and Maven:

```bash
bash scripts/setup.sh        # creates DB, enables pg_stat_statements, loads data, builds, starts the app
bash scripts/status.sh
bash scripts/bench.sh all    # healthy baseline
bash incidents/01_missing_index.sh
# ...follow RUNBOOK.md, then:
bash incidents/reset.sh
```

Endpoints (port 8095): `/health`, `/customers/{id}/orders`, `/customers/search?email=`,
`/orders/by-day?date=YYYY-MM-DD`, `/dashboard/recent`, `/reports/orders.csv`.
