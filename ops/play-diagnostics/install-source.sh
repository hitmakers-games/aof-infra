#!/bin/bash
# Add-on for a host with AOF-3707 and a working signed HTTPS exporter.
set -euo pipefail
cd "$(dirname "$0")"
test "$(id -u)" = 0
case "${1:-}" in EN|RU) world=$1 ;; *) echo 'Usage: install-source.sh EN|RU [database]' >&2; exit 2 ;; esac
database=${2:-aof}
[[ "$database" =~ ^[a-zA-Z0-9_]+$ ]]
grep -qx "WORLD=$world" /etc/mobile-stats/export.env
test -s /etc/mobile-stats/ingest.token
test -f /etc/mobile-stats/pg_service.conf
test -x /usr/bin/python3
id aof_mobile_report >/dev/null
runuser -u postgres -- psql -d "$database" -Xq -v ON_ERROR_STOP=1 < source.sql
install -d -o root -g root -m 755 /opt/play-diagnostics
install -o root -g root -m 644 collect.py /opt/play-diagnostics/collect.py
install -o root -g root -m 644 play-diagnostics.service play-diagnostics.timer /etc/systemd/system/
systemctl daemon-reload
systemctl start play-diagnostics.service
systemctl enable --now play-diagnostics.timer
systemctl is-active play-diagnostics.timer
