#!/bin/sh
set -eu
python3 /usr/local/bin/netgw_init.py
mkdir -p /run/nginx
/mihomo -f /root/.config/mihomo/config.yaml &
pid=$!
nginx -g 'daemon off;' &
npid=$!
python3 /usr/local/bin/netgw_guard.py &
gpid=$!
python3 /usr/local/bin/netgw_defaults.py || true &
trap 'kill -TERM "$pid" "$npid" "$gpid" 2>/dev/null || true' TERM INT
wait "$pid"
