# RUNBOOK — slow-queries-l2-lab

General flow for any "it's slow" ticket:

1. **Measure the symptom** — `bash scripts/bench.sh <endpoint>` (avg, p95, errors).
2. **Find the query** — `bash scripts/topq.sh` (by total time) or `topq.sh calls` (by count).
3. **Prove the cause** — `bash scripts/explain.sh <name>`: read the plan bottom-up.
4. **Fix the safe way** — index with `CONCURRENTLY`, or roll back / hand the code fix to dev.
5. **Verify** — reset stats, bench again, compare before/after.

How to read `EXPLAIN (ANALYZE, BUFFERS)`:

| You see | Meaning |
|---------|---------|
| `Seq Scan` / `Parallel Seq Scan` on a big table | reading every row; usually a missing or unusable index |
| `Rows Removed by Filter: 666665` | rows read and thrown away = wasted work |
| `Index Scan` / `Bitmap Index Scan` | the index is being used |
| `Buffers: shared hit=... read=...` | 8 KB pages from cache (hit) or disk (read); fewer is better |
| `actual time=... rows=... loops=N` | real time and rows; multiply by loops |

---

## INC-01 — Missing index after a release

```bash
bash incidents/01_missing_index.sh
bash scripts/topq.sh
```

Top of the list: `SELECT id, status, total, created_at FROM orders WHERE customer_id = $1 ...`
with a high **mean_ms** and a huge **blocks** count for queries that return ~4 rows each.

```bash
bash scripts/explain.sh customer
bash scripts/status.sh            # the Indexes section: idx_orders_customer_id is gone
```

Evidence: `Parallel Seq Scan on orders`, `Filter: (customer_id = 12345)`,
`Rows Removed by Filter` ≈ 666k per worker (all 2M rows read to return 4).

Fix (production-safe: does not block reads/writes on the table while it builds):

```bash
bash scripts/sql.sh -c "CREATE INDEX CONCURRENTLY idx_orders_customer_id ON orders (customer_id);"
bash scripts/explain.sh customer     # now: Index Scan using idx_orders_customer_id
bash scripts/topq.sh reset && bash scripts/bench.sh customer 60 6
```

Measured in the lab (60 requests, 6 in parallel):

| pg_stat_statements | Without index | With index |
|---|---|---|
| mean_ms | 255.90 | 0.34 |
| total_ms (60 calls) | 15,353.8 | 20.6 |
| blocks | 1,057,242 (~17,600 per call = whole table) | 416 (~7 per call) |

Single `EXPLAIN ANALYZE`: 126.9 ms → 0.6 ms; buffers 17,653 → 13.

Notes for the interview:
- Plain `CREATE INDEX` takes a lock that **blocks writes** for the whole build. In prod use `CONCURRENTLY`
  (slower, cannot run inside a transaction, and if it fails it leaves an `INVALID` index to drop and retry).
- Root cause is the migration, not the database: ask for the migration to be fixed so the next deploy
  doesn't drop it again.

---

## INC-02 — N+1 queries

```bash
bash incidents/02_n_plus_one.sh
bash scripts/topq.sh          # nothing looks slow...
bash scripts/topq.sh calls    # ...but one query has a gigantic call count
```

Evidence: `SELECT name FROM customers WHERE id = $1` with **calls ≈ 500 × requests** and mean ≈ 0.01–0.05 ms,
next to `SELECT id, customer_id, total FROM orders ORDER BY created_at DESC LIMIT $1` with calls = requests.
That ratio (500:1) is the N+1 fingerprint: 1 query for the list + 1 query per row.

```bash
curl -s http://localhost:8095/dashboard/recent | head -c 60; echo     # "db_queries":501
```

The cost is not the SQL, it's **501 network round trips** per page, plus 501 parse/execute cycles on the DB.

What L2 hands to the developer: the endpoint, the two queries from `pg_stat_statements`, the call ratio,
and the code location (`OrdersApi.dashboard()`, the `for` loop running `SELECT name FROM customers WHERE id = ?`).
The fix is one query with a `JOIN` (or `WHERE id IN (...)` / `ANY(?)` in one batch):

```bash
bash scripts/explain.sh dashboard                 # the single JOIN query
bash scripts/config.sh set dashboard.mode join    # "deploy" the developer's fix
bash scripts/topq.sh reset && bash scripts/bench.sh dashboard 30 4
curl -s http://localhost:8095/dashboard/recent | head -c 60; echo     # "db_queries":1
```

Measured in the lab (30 dashboard loads, 4 in parallel):

| | loop (N+1) | JOIN |
|---|---|---|
| statements per page | 501 | 1 |
| statements in pg_stat_statements | 15,030 | 30 |
| blocks | 75,150 | 75,150 (identical) |
| DB time (sum) | 178 ms | 254 ms |
| app avg / p95 | 89.0 / 216.8 ms | 24.4 / 65.2 ms |

Key lesson: **the N+1 fix did not reduce database work** (same blocks, DB time even slightly higher).
It removed 500 round trips per page. The gain only shows up end to end (client-side latency), and here the
app and DB share one VM; across a real network (~0.5–1 ms per round trip) the difference is far larger.

---

## INC-03 — The index exists but is not used

```bash
bash incidents/03_index_not_used.sh
bash scripts/status.sh      # idx_customers_email (email) and idx_orders_created_at (created_at) exist
bash scripts/topq.sh
```

### a) `lower(email)`

```bash
bash scripts/explain.sh email
```

Evidence: `Parallel Seq Scan on customers`, `Filter: (lower(email) = ...)`.
An index on `email` stores `User300@Example.com`; the query asks for `lower(email)`, a different value,
so the index can't answer it. (Emails are stored with mixed case, so dropping `lower()` would
silently miss customers — that is not a valid fix.)

Fix: an **expression index** on exactly what the query filters on, then drop the useless one:

```bash
bash scripts/sql.sh -c "CREATE INDEX CONCURRENTLY idx_customers_lower_email ON customers (lower(email));"
bash scripts/sql.sh -c "DROP INDEX CONCURRENTLY idx_customers_email;"
bash scripts/explain.sh email          # Bitmap Index Scan, but still estimates rows=2500
bash scripts/sql.sh -c "ANALYZE customers;"
bash scripts/explain.sh email          # Index Scan, rows=1 estimated and actual
```

The planner had no statistics for `lower(email)` (default guess 0.5% = 2,500 rows). An expression index lets
PostgreSQL keep statistics for the expression, but they are only gathered by `ANALYZE` (or autovacuum).
**After creating an expression index, run ANALYZE.** Measured: 73.9 ms → 0.12 ms; 5,852 → 4 blocks.

### b) `date(created_at) = ?`

```bash
bash scripts/explain.sh day
```

Evidence: `Parallel Seq Scan on orders`, `Filter: (date(created_at) = ...)`, ~2,700 rows kept out of 2M.

Try the "obvious" fix and read the error:

```bash
bash scripts/sql.sh -c "CREATE INDEX ON orders ((date(created_at)));"
# ERROR:  functions in index expression must be marked IMMUTABLE
```

`created_at` is `timestamptz`; converting it to a date depends on the session time zone, so PostgreSQL
won't index it. The fix is in the query: compare the raw column against a **range**:

```bash
bash scripts/explain.sh day-range      # Bitmap Index Scan on idx_orders_created_at
bash scripts/config.sh set byday.mode range
bash scripts/topq.sh reset && bash scripts/bench.sh email 40 4 && bash scripts/bench.sh day 40 4
```

Rule to remember: **a function or cast on the indexed column (`WHERE f(col) = x`) disables a plain index.**
Either index the expression (only if the function is IMMUTABLE, like `lower()`), or rewrite so the column
is left bare (`col >= a AND col < b`). Check the rewrite returns the same rows (here 2,732 both ways).

Measured: 189.9 ms → 40.8 ms; 17,539 → 2,536 blocks. Why not ~1 ms? `Heap Blocks: exact=2526`: the lab
generated dates at random, so one day's orders are scattered in ~2,500 different blocks (low *correlation*
between physical order and index order). Real orders are inserted chronologically and sit together.

Note: benchmark a few minutes after a restart — a fresh JVM (JIT, prepared statements) is slower at first.

---

## INC-04 — OutOfMemoryError in the CSV export

```bash
bash incidents/04_report_oom.sh
bash scripts/status.sh
```

Evidence from the lab run (timeline):

```bash
sudo journalctl -u orders-api -n 40 --no-pager
```

| Time | Log |
|---|---|
| 15:10:51 | `REPORT start mode=list heapUsed=6MB` — the trigger |
| 15:10:53 | `java.lang.OutOfMemoryError: Java heap space` → `Dumping heap to /var/tmp/orders-api/java_pid473486.hprof` |
| 15:10:53 | `OutOfMemoryError thrown from the UncaughtExceptionHandler in thread "HTTP-Dispatcher"` |
| 15:10:56 | `Heap dump file created [159994027 bytes in 3.890 secs]` → `Terminating due to ...OutOfMemoryError` |
| 15:10:56 | systemd: `Main process exited, code=exited, status=3/NOTIMPLEMENTED` |
| 15:11:00 | systemd: `Scheduled restart job, restart counter is at 1` → new PID |

About 9 seconds without service for every customer, caused by one report.

**The OOM was thrown in the HTTP-Dispatcher thread: the victim, not the culprit.** An OutOfMemoryError hits
whichever thread asks for memory next. Reading only the stack trace would blame the HTTP server; the log
line 2 seconds earlier (`REPORT start`) and the heap dump point to the real cause.

```bash
ls -lt /var/log/orders-api/          # one gc-<pid>.log per JVM; the crashed one is the second newest
sudo tail -n 15 "$(ls -t /var/log/orders-api/gc-*.log | sed -n 2p)"
```
- `Pause Full (G1 Compaction Pause) 127M->127M(128M) 56-93ms`, six of them back to back in ~0.5 s,
  plus `Evacuation Failure`: **GC thrashing**. Full GCs stop the whole app and free nothing, because the
  heap is full of *live* data (the list the code is still filling), not garbage.

```bash
sudo ls -lh /var/tmp/orders-api/     # java_pid<PID>.hprof, ~153 MB, mode -rw------- 
```
The heap dump holds real customer data: treat it as sensitive, hand it to the developer (Eclipse MAT),
then delete it.

Root cause (`OrdersApi.report()`, `list` mode): `SELECT ... FROM orders` with the driver's default
`fetchSize=0` means **pgjdbc downloads all 2M rows into memory** before `rs.next()` returns the first one,
and the code then copies them into an `ArrayList`. 128 MB of heap can't hold it.

Fix (developer): stream with a server-side cursor — `setAutoCommit(false)` + `setFetchSize(2000)`, write each
row to the response and keep nothing. (Both are needed: pgjdbc ignores fetchSize when autocommit is on.)

```bash
bash scripts/config.sh set report.mode streaming
curl -s -o /dev/null -w "HTTP %{http_code}, %{size_download} bytes, %{time_total}s\n" http://localhost:8095/reports/orders.csv
sudo journalctl -u orders-api -n 3 --no-pager -o cat      # REPORT done rows=2000000 heapUsed=..MB
bash scripts/status.sh
```

Measured: `HTTP 200, 114805322 bytes, 2.7s`; heap 11 MB at start → 42 MB at the end, for 2,000,000 rows,
inside the same 128 MB heap that died before. Memory now depends on the batch size, not on the table size.

Notes:
- `restarts` in status.sh is systemd's NRestarts (automatic restarts only). A manual `systemctl restart`
  (what config.sh does) resets it to 0, so read it right after the crash, not after redeploying.
- The app logs `WARN SLOW` for anything over 500 ms, so a 2.7 s export is flagged. In production you'd set
  latency thresholds per endpoint: 2.7 s for a 115 MB export is fine; for a page it's an incident.

Short-term L2 mitigation while dev fixes it: roll back to the previous version, or schedule the export
off-hours. **Raising -Xmx is not the fix** — the data grows every month and you'd OOM again later.
Clean the heap dump after handing it over: dumps fill disks (see the disk-full lab).

Related anti-pattern (no incident here): `LIMIT 50 OFFSET 500000` pagination reads and throws away 500k rows
per page; the fix is keyset pagination (`WHERE id > :last_id ORDER BY id LIMIT 50`).

---

## Build notes

- Maven compiler plugin pinned to 3.13.0 with `<release>21</release>` (Ubuntu's default plugin fails with
  "Source option 5 is no longer supported").
- `setup.sh` restarts PostgreSQL once to load `pg_stat_statements` via `shared_preload_libraries`.
- On a Multipass mounted folder, avoid `sed -i` on repo files (Operation not permitted); the scripts only
  edit `/opt/orders-api/app.properties`, which lives inside the VM.

## Reset

```bash
bash incidents/reset.sh
```
