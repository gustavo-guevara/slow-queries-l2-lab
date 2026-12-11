#!/usr/bin/env bash
# Show or change the app's runtime config, then restart (stands in for a deployment).
#   bash scripts/config.sh show
#   bash scripts/config.sh set <key> <value>     e.g. set dashboard.mode join
APP_CFG=/opt/orders-api/app.properties
case "${1:-show}" in
  show) grep -vE '^\s*(#|$)' "$APP_CFG" | grep -v password ;;
  set)
    KEY="$2"; VAL="$3"
    [[ -z "$KEY" || -z "$VAL" ]] && { echo "Usage: config.sh set <key> <value>"; exit 1; }
    grep -q "^$KEY=" "$APP_CFG" || { echo "Unknown key: $KEY"; exit 1; }
    sudo sed -i "s|^$KEY=.*|$KEY=$VAL|" "$APP_CFG"
    echo "Set $KEY=$VAL. Restarting orders-api..."
    sudo systemctl restart orders-api
    for i in $(seq 1 30); do curl -fs http://localhost:8095/health >/dev/null && { echo "UP"; exit 0; }; sleep 1; done
    echo "Not up after 30s. Check: journalctl -u orders-api -n 50"; exit 1 ;;
  *) echo "Usage: config.sh show | set <key> <value>"; exit 1 ;;
esac
