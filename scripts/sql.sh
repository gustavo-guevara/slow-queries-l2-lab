#!/usr/bin/env bash
# Open psql on orders_lab as the postgres superuser.
#   bash scripts/sql.sh                      -> interactive psql (exit with \q)
#   bash scripts/sql.sh -c "SELECT 1;"       -> run one statement
cd /tmp && exec sudo -u postgres psql -P pager=off -d orders_lab "$@"
