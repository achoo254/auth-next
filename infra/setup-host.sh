#!/bin/bash
# Admin-only host setup of the IdP, run as root on the server from a copy of infra/ (never from a release that CI
# uploaded; the deploy user cannot run it):
#   bash <copy>/infra/setup-host.sh   (the copy in a fresh `mktemp -d`, see docs/deployment-guide.md)
# Idempotent. Installs what a release may never change on the host:
#   - the system user `hoandat-auth` the IdP runs as (no login shell, home /var/www/hoandat-auth, which stays
#     root:root 751);
#   - .env and secrets/ owned by that user, modes untouched (600 files, 700 directory);
#   - releases/ readable by that user only (root:hoandat-auth, no access for others);
#   - the unit /etc/systemd/system/hoandat-auth.service (from systemd/ next to this script) and daemon-reload;
#   - the activation command /usr/local/sbin/hoandat-auth-activate-incoming (activate-incoming.sh next to it);
#   - the backup script the root cron runs, /var/www/hoandat-auth/infra/backup-auth-db.sh (root-owned).
# Then, when a release is current: refuses while pm2 still has a process `hoandat-auth` (the IdP moved to the unit
# for good; remove that process by hand), otherwise restarts the unit and waits 20 s for /healthz.
# nginx, the env file contents and the cron entry itself are not touched.
set -euo pipefail
ROOT=/var/www/hoandat-auth
APP_USER=hoandat-auth
UNIT=hoandat-auth
HERE="$(cd "$(dirname "$0")" && pwd)"
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
[ -f "$HERE/systemd/$UNIT.service" ] && [ -f "$HERE/activate-incoming.sh" ] && [ -f "$HERE/backup-auth-db.sh" ] ||
	{ echo "run from a copy of infra/ (systemd/, activate-incoming.sh, backup-auth-db.sh)" >&2; exit 2; }
case "$HERE" in "$ROOT"/ci-incoming/* | "$ROOT"/releases/* | "$ROOT"/current/*) echo "run from an admin copy of infra/, not from an upload" >&2; exit 2 ;; esac
[ -s "$ROOT/.env" ] && [ -s "$ROOT/secrets/signing-keys.json" ] || { echo "no .env or signing keys: run infra/setup-server.sh first" >&2; exit 1; }
/opt/node22/bin/node -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && b >= 12) ? 0 : 1)' ||
	{ echo "/opt/node22/bin/node is missing or older than 22.12 (package.json engines)" >&2; exit 1; }

# The activation holds the same lock: no release switches while the IdP changes hands.
exec 9>/run/hoandat-auth-activate.lock
flock -w 600 9 || { echo "an activation still holds /run/hoandat-auth-activate.lock" >&2; exit 1; }

echo "== user, files, unit, activation command, backup script"
id "$APP_USER" >/dev/null 2>&1 || useradd --system --home-dir "$ROOT" --shell /sbin/nologin "$APP_USER"
# The activation refuses a root that another user owns or may write (it is the app user's home, never its own).
chown root:root "$ROOT"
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
# The cron (root, 02:30) calls this path, left from the layout before releases; only this admin path installs it.
install -d -m 755 -o root -g root "$ROOT/infra"
install -m 755 -o root -g root "$HERE/backup-auth-db.sh" "$ROOT/infra/backup-auth-db.sh"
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

# The IdP runs under systemd; pm2 (root's nvm, still running other apps) must not have it any more: a pm2 process
# would hold port 4500 and nothing here starts a release's own pm2 file as root. `pm2 describe` lists a known
# process with its "script path"; pm2 calls must not inherit the lock (fd 9).
pm2_out="$(
	exec 9>&-
	export HOME=/root PATH="/usr/local/bin:$PATH"
	set +eu
	# shellcheck disable=SC1091
	source /root/.nvm/nvm.sh >/dev/null 2>&1
	command -v pm2 >/dev/null || exit 0
	pm2 describe "$UNIT" 2>&1
)" || true
if [[ "$pm2_out" == *"script path"* ]]; then
	echo "pm2 still has a process $UNIT: check that the unit serves, then pm2 delete $UNIT && pm2 save, and run this again" >&2
	exit 1
fi

echo "== restart the unit"
systemctl restart "$UNIT"
if healthy; then echo "healthz ok: setup done"; exit 0; fi
journalctl -u "$UNIT" -n 40 --no-pager || true
echo "the unit is not healthy" >&2
exit 1
