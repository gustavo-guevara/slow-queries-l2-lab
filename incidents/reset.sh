#!/usr/bin/env bash
# Return the lab to the healthy baseline.
S="$(cd "$(dirname "$0")/../scripts" && pwd)"
cd /tmp
P="sudo -u postgres psql -d orders_lab -q"
echo "Restoring indexes..."
$P -c "CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_orders_customer_id ON orders (customer_id);"
$P -c "CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_orders_created_at ON orders (created_at);"
$P -c "CREATE INDEX CONCURRENTLY IF NOT EXISTS idx_customers_lower_email ON customers (lower(email));"
$P -c "DROP INDEX IF EXISTS idx_customers_email;"
echo "Restoring config..."
sudo cp "$S/../config/app.properties" /opt/orders-api/app.properties
sudo chown ordersapi:ordersapi /opt/orders-api/app.properties
sudo systemctl restart orders-api
sudo systemctl reset-failed orders-api 2>/dev/null
echo "Removing heap dumps..."
sudo find /var/tmp/orders-api -name '*.hprof' -delete
sudo find /var/log/orders-api -name 'gc-*.log*' -mmin +1 -delete
for i in $(seq 1 30); do curl -fs http://localhost:8095/health >/dev/null && break; sleep 1; done
bash "$S/topq.sh" reset >/dev/null
echo "Lab reset. App: $(curl -fs http://localhost:8095/health || echo 'NOT UP')"
