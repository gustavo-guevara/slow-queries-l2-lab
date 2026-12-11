#!/usr/bin/env bash
# One-time setup for slow-queries-l2-lab. Run inside the VM from the repo folder:
#   bash scripts/setup.sh            (add --reload to rebuild the data)
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
APP=/opt/orders-api
RELOAD="${1:-}"

step() { echo; echo "==> $*"; }

step "Checking tools"
for t in psql java mvn curl; do
  command -v "$t" >/dev/null || { echo "Missing: $t"; exit 1; }
done
java -version 2>&1 | head -1

step "Database role and database"
cd /tmp
sudo -u postgres psql -q -v ON_ERROR_STOP=1 <<'SQL'
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ordersapp') THEN
    CREATE ROLE ordersapp LOGIN PASSWORD 'orderspass';
  END IF;
END $$;
SQL
if ! sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='orders_lab'" | grep -q 1; then
  sudo -u postgres createdb orders_lab
fi

step "pg_stat_statements (needs one PostgreSQL restart the first time)"
LIBS="$(sudo -u postgres psql -tAc 'SHOW shared_preload_libraries')"
if [[ "$LIBS" != *pg_stat_statements* ]]; then
  NEW="pg_stat_statements"; [[ -n "$LIBS" ]] && NEW="$LIBS,pg_stat_statements"
  sudo -u postgres psql -qc "ALTER SYSTEM SET shared_preload_libraries = '$NEW';"
  echo "Restarting PostgreSQL (other labs using it will reconnect)..."
  sudo systemctl restart postgresql
  for i in $(seq 1 30); do pg_isready -q && break; sleep 1; done
fi
sudo -u postgres psql -d orders_lab -qc "CREATE EXTENSION IF NOT EXISTS pg_stat_statements;"
echo "shared_preload_libraries = $(sudo -u postgres psql -tAc 'SHOW shared_preload_libraries')"

step "Schema and synthetic data (500k customers, 2M orders)"
HAS_DATA="$(sudo -u postgres psql -d orders_lab -tAc "SELECT to_regclass('public.orders') IS NOT NULL")"
if [[ "$HAS_DATA" == "t" && "$RELOAD" != "--reload" ]]; then
  echo "Data already loaded (use --reload to rebuild it)."
else
  echo "Loading... this takes about 30-60 seconds."
  time sudo -u postgres psql -d orders_lab -q < "$REPO/sql/schema.sql"
fi
sudo -u postgres psql -d orders_lab -qc "GRANT SELECT ON ALL TABLES IN SCHEMA public TO ordersapp;"
sudo -u postgres psql -d orders_lab -c "SELECT (SELECT count(*) FROM customers) AS customers, (SELECT count(*) FROM orders) AS orders, pg_size_pretty(pg_database_size('orders_lab')) AS db_size;"

step "Building the Java app with Maven"
cd "$REPO"
mvn -q -B clean package
ls -1 target/orders-api.jar target/lib/

step "Installing to $APP"
id ordersapi >/dev/null 2>&1 || sudo useradd --system --no-create-home --shell /usr/sbin/nologin ordersapi
sudo mkdir -p "$APP/lib" /var/log/orders-api /var/tmp/orders-api
sudo rm -f "$APP"/lib/*.jar
sudo cp target/orders-api.jar "$APP/"
sudo cp target/lib/*.jar "$APP/lib/"
sudo cp config/app.properties "$APP/app.properties"
sudo chown -R ordersapi:ordersapi "$APP" /var/log/orders-api /var/tmp/orders-api
sudo cp systemd/orders-api.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable orders-api >/dev/null 2>&1
sudo systemctl restart orders-api

step "Waiting for /health"
for i in $(seq 1 30); do
  if curl -fs http://localhost:8095/health >/dev/null; then echo "orders-api is UP"; break; fi
  sleep 1
  [[ $i == 30 ]] && { echo "Not up after 30s. Check: journalctl -u orders-api -n 50"; exit 1; }
done

sudo -u postgres psql -d orders_lab -qc "SELECT pg_stat_statements_reset();" >/dev/null
echo
echo "Setup complete. Next: bash scripts/status.sh  and  bash scripts/bench.sh all"
