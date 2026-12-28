#!/bin/sh
# Run as root on the intended game host. Supply a separate per-world token file.
set -eu
umask 077
cd "$(dirname "$0")"
test "$(id -u)" -eq 0 || { echo "Run the installer as root" >&2; exit 1; }
case "${1:-}" in RU|EN) world="$1" ;; *) echo "Usage: install-source.sh RU|EN /path/to/ingest.token [dbname]" >&2; exit 2 ;; esac
token=${2:?Missing token file}
db=${3:-aof}
case "$db" in ''|*[!A-Za-z0-9_]*) exit 2 ;; esac
reporter=aof_mobile_report
dest=/opt/mobile-stats
config=/etc/mobile-stats
for tool in systemctl runuser psql python3 useradd; do command -v "$tool" >/dev/null; done
test -f "$token" && test ! -L "$token" || exit 2
python3 -I - "$world" "$token" <<'PY'
# Prevent a mix-up between hosts. The server independently verifies the signature.
import base64, json, pathlib, sys, time
payload = pathlib.Path(sys.argv[2]).read_text().strip().split('.')[1]
claims = json.loads(base64.urlsafe_b64decode(payload+'==='))
if (claims.get('role')!='mobile_'+sys.argv[1].lower() or claims.get('aud')!='aof-mobile-ingest'
        or claims.get('exp',0)<time.time()+86400):
    sys.exit('Check the host and the token expiry')
PY
for path in "$dest" "$config" /etc/systemd/system/mobile-stats.service /etc/systemd/system/mobile-stats.timer; do
    if [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$config/installed-3707" ]; }; then
        echo "Existing unrelated path: $path" >&2; exit 1
    fi
done
if [ -f "$config/installed-3707" ]; then
    grep -qx "WORLD=$world" "$config/export.env"
    grep -qx "dbname=$db" "$config/pg_service.conf"
fi
if id "$reporter" >/dev/null 2>&1; then
    test -f "$config/installed-3707" || { echo 'Unrelated service account' >&2; exit 1; }
else
    useradd --system --user-group --home-dir /nonexistent --shell /usr/sbin/nologin "$reporter"
fi
install -d -o root -g "$reporter" -m 0750 "$config" "$dest"
touch "$config/installed-3707"
printf '[game]\nhost=/var/run/postgresql\ndbname=%s\nuser=%s\n' "$db" "$reporter" > "$config/pg_service.conf"
if [ ! -f "$config/export.env" ]; then
    printf 'WORLD=%s\nTRANSPORT=https\n' "$world" > "$config/export.env"
fi
chown root:"$reporter" "$config/pg_service.conf" "$config/export.env"
chmod 0640 "$config/pg_service.conf" "$config/export.env"
install -o root -g "$reporter" -m 0640 "$token" "$config/ingest.token"
for name in collect.sh export.sql upload.py; do
    install -o root -g "$reporter" -m 0640 "$name" "$dest/$name"
done
exec 3< source-access.sql
stage=$PWD
cd /
runuser -u postgres -- psql -X -v ON_ERROR_STOP=1 -d "$db" <&3
exec 3<&-
runuser -u "$reporter" -- env PGSERVICEFILE="$config/pg_service.conf" psql -XwAt service=game \
    -v ON_ERROR_STOP=1 -c 'SELECT current_database(),current_user; SHOW transaction_read_only;'
install -m 0644 "$stage/mobile-stats.service" "$stage/mobile-stats.timer" /etc/systemd/system/
systemctl daemon-reload
systemctl start mobile-stats.service
systemctl enable --now mobile-stats.timer
systemctl list-timers mobile-stats.timer --no-pager
systemctl show mobile-stats.service -p Result -p ExecMainStatus
