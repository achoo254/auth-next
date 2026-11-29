#!/bin/bash
# Admin-only host setup of the IdP, run as root on the server from a copy of infra/ (never from a release that CI
# uploaded; the deploy user cannot run it):
#   bash infra/setup-host.sh   (from that copy, e.g. /tmp/hoandat-auth-setup/infra/setup-host.sh)
# Idempotent. Installs what a release may never change on the host:
#   - the system user `hoandat-auth` the IdP runs as (no login shell, home /var/www/hoandat-auth);
#   - .env and secrets/ owned by that user, modes untouched (600 files, 700 directory);
#   - releases/ readable by that user only (root:hoandat-auth, no access for others);
#   - the unit /etc/systemd/system/hoandat-auth.service (from systemd/ next to this script) and daemon-reload;
#   - the activation command /usr/local/sbin/hoandat-auth-activate-incoming (activate-incoming.sh next to it).
# Then the cut-over, once, while pm2 still runs the IdP: stop and delete only the pm2 process `hoandat-auth` (other
# apps share that pm2 daemon) and save the pm2 list, enable and start the unit, wait 20 s for /healthz. If the unit
# does not come up it is stopped and disabled, the pm2 process is started again exactly as the activation used to
# start it (current/infra/ecosystem.config.cjs, then pm2 save) and the script exits 1. Run again after a unit change:
# then the unit is only restarted and checked. nginx, the env file contents and the backup cron are not touched.
set -euo pipefail
ROOT=/var/www/hoandat-auth
APP_USER=hoandat-auth
UNIT=hoandat-auth
HERE="$(cd "$(dirname "$0")" && pwd)"
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
[ -f "$HERE/systemd/$UNIT.service" ] && [ -f "$HERE/activate-incoming.sh" ] || { echo "run from a copy of infra/ (systemd/, activate-incoming.sh)" >&2; exit 2; }
case "$HERE" in "$ROOT"/ci-incoming/* | "$ROOT"/releases/* | "$ROOT"/current/*) echo "run from an admin copy of infra/, not from an upload" >&2; exit 2 ;; esac
[ -s "$ROOT/.env" ] && [ -s "$ROOT/secrets/signing-keys.json" ] || { echo "no .env or signing keys: run infra/setup-server.sh first" >&2; exit 1; }
/opt/node22/bin/node -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && b >= 12) ? 0 : 1)' ||
	{ echo "/opt/node22/bin/node is missing or older than 22.12 (package.json engines)" >&2; exit 1; }

# The activation holds the same lock: no release switches while the IdP changes hands.
exec 9>/run/hoandat-auth-activate.lock
flock -w 600 9 || { echo "an activation still holds /run/hoandat-auth-activate.lock" >&2; exit 1; }

echo "== user, files, unit, activation command"
id "$APP_USER" >/dev/null 2>&1 || useradd --system --home-dir "$ROOT" --shell /sbin/nologin "$APP_USER"
chmod 751 "$ROOT"
chown "$APP_USER:$APP_USER" "$ROOT/.env"
chown -R "$APP_USER:$APP_USER" "$ROOT/secrets"
install -d -m 750 -o root -g "$APP_USER" "$ROOT/releases"
for release in "$ROOT"/releases/*/; do
	[ -d "$release" ] || continue
	chown -R "root:$APP_USER" "$release" && chmod -R g+rX,g-w,o-rwx "$release"
done
install -m 644 -o root -g root "$HERE/systemd/$UNIT.service" "/etc/systemd/system/$UNIT.service"
install -m 755 -o root -g root "$HERE/activate-incoming.sh" /usr/local/sbin/hoandat-auth-activate-incoming
systemctl daemon-reload
systemctl enable "$UNIT" >/dev/null

# A new host has no release yet: the first activation starts the unit.
if [ ! -L "$ROOT/current" ]; then
	echo "setup done; no release at $ROOT/current yet: deploy, the activation starts the unit"
	exit 0
fi

healthy() {
	for _ in $(seq 1 20); do
		curl -fsS --max-time 3 http://127.0.0.1:4500/healthz >/dev/null && return 0
		sleep 1
	done
	return 1
}

# pm2 and the Node it runs on live in root's nvm and /usr/local/bin. pm2 calls must not inherit the lock (fd 9), or
# a daemon they start would hold it after this run.
export PATH="/usr/local/bin:$PATH"
pm2_ok=0
if [ -s /root/.nvm/nvm.sh ]; then
	# shellcheck disable=SC1091
	source /root/.nvm/nvm.sh >/dev/null
	command -v pm2 >/dev/null && pm2_ok=1
fi
# `pm2 describe` lists a known process with its "script path"; an unknown name only gets a warning.
if [ "$pm2_ok" = 1 ] && pm2 describe "$UNIT" 2>&1 9>&- | grep -q 'script path'; then
	# The way back starts pm2 exactly as the old activation did; without that file there is no way back.
	[ -f "$ROOT/current/infra/ecosystem.config.cjs" ] ||
		{ echo "pm2 runs $UNIT but current/infra/ecosystem.config.cjs is missing: no way back, cut-over refused" >&2; exit 1; }
	echo "== cut-over: pm2 process $UNIT -> systemd unit $UNIT"
	pm2 delete "$UNIT" 9>&- >/dev/null
	pm2 save 9>&- >/dev/null
	if systemctl restart "$UNIT" && healthy; then
		echo "healthz ok: the IdP now runs as $APP_USER under systemd"
		exit 0
	fi
	journalctl -u "$UNIT" -n 40 --no-pager || true
	echo "the unit did not come up: back to pm2" >&2
	systemctl disable --now "$UNIT" >/dev/null 2>&1 || true
	pm2 start "$ROOT/current/infra/ecosystem.config.cjs" --update-env 9>&- && pm2 save 9>&- >/dev/null
	if healthy; then echo "pm2 runs the IdP again and it is healthy" >&2; else echo "pm2 runs the IdP again but /healthz does not answer" >&2; fi
	exit 1
fi

echo "== no pm2 process $UNIT: restart the unit"
systemctl restart "$UNIT"
if healthy; then echo "healthz ok: setup done"; exit 0; fi
journalctl -u "$UNIT" -n 40 --no-pager || true
echo "the unit is not healthy" >&2
exit 1
