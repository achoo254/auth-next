#!/bin/bash
# Activates an auth-next release uploaded to /var/www/hoandat-auth/ci-incoming/<release-id> (by CI as
# `hoandat-auth-deploy`, or by infra/deploy.sh). Installed as root at /usr/local/sbin/hoandat-auth-activate-incoming;
# `hoandat-auth-deploy` may run only this command through sudo (infra/setup-deploy-user.sh).
#   hoandat-auth-activate-incoming <release-id>
# One activation at a time (flock). The upload becomes a root-owned releases/<id> (rejected if it holds links or
# special files or misses a part), gets production dependencies and builds its indexes while the running release
# still serves (a failure there leaves everything as it was); both run as the app user `hoandat-auth`, never as root.
# Then `current` points to it, the hoandat-auth unit restarts and /healthz must answer within 20 s; otherwise the
# previous release comes back and the script exits 1. .env, secrets/ and backups/ stay in /var/www/hoandat-auth,
# outside the releases. Keeps the 5 newest releases.
# The release never changes the host: the systemd unit and this script itself are installed only by
# infra/setup-host.sh from an admin login. A release whose unit differs from the installed one gets a warning, and
# its code is activated anyway.
set -euo pipefail
ROOT=/var/www/hoandat-auth
APP_USER=hoandat-auth
UNIT=hoandat-auth
PNPM="npx --yes pnpm@11.9.0"
ID="${1:?usage: hoandat-auth-activate-incoming <release-id>}"
[[ "$ID" =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{12}$ ]] || { echo "bad release id" >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
# Until infra/setup-host.sh has moved the IdP to its unit, the upload stays where it is.
[ -f "/etc/systemd/system/$UNIT.service" ] || { echo "no $UNIT.service: run infra/setup-host.sh from an admin login first" >&2; exit 1; }

# One activation at a time: a CI deploy and a manual release from a dev machine may meet.
exec 9>/run/hoandat-auth-activate.lock
flock -w 600 9 || { echo "another activation still holds /run/hoandat-auth-activate.lock" >&2; exit 1; }

# sudo keeps only the secure path; the Node the app user can run is /opt/node22 (the one the unit runs).
export PATH="/opt/node22/bin:$PATH"

SRC="$ROOT/ci-incoming/$ID"
DST="$ROOT/releases/$ID"
[ ! -e "$DST" ] || { echo "release $ID already exists" >&2; exit 2; }
[ -d "$SRC" ] && [ ! -L "$SRC" ] || { echo "incoming release $ID missing" >&2; exit 2; }
install -d -m 750 -o root -g "$APP_USER" "$ROOT/releases"
mv "$SRC" "$DST"
chown -R root:root "$DST"
reject() {
	rm -rf "${DST:?}"
	echo "incoming release $ID $1" >&2
	exit 2
}
[ -z "$(find "$DST" ! -type f ! -type d -print -quit)" ] || reject "has links or special files"
for part in dist/server.mjs dist/create-indexes.mjs package.json pnpm-lock.yaml static brand infra/systemd/$UNIT.service; do
	[ -e "$DST/$part" ] || reject "has no $part"
done

echo "== production dependencies and indexes (the running release keeps serving)"
# Install scripts of the dependencies run as the app user, which runs this code anyway, in a throwaway home.
chown -R "$APP_USER:$APP_USER" "$DST"
INSTALL_HOME="$(mktemp -d)"
chown "$APP_USER:$APP_USER" "$INSTALL_HOME"
if ! runuser -u "$APP_USER" -- env HOME="$INSTALL_HOME" npm_config_cache="$INSTALL_HOME/npm" PATH="$PATH" \
	MONGOMS_DISABLE_POSTINSTALL=1 sh -c "cd '$DST' && $PNPM install --prod --frozen-lockfile --reporter=silent"; then
	rm -rf "$INSTALL_HOME"
	reject "failed to install its production dependencies"
fi
rm -rf "$INSTALL_HOME"
# Readable by the app user, by nobody else; only root may change it.
chown -R "root:$APP_USER" "$DST" && chmod -R g+rX,g-w,o-rwx "$DST"
(cd "$DST" && runuser -u "$APP_USER" -- /opt/node22/bin/node --env-file="$ROOT/.env" dist/create-indexes.mjs) ||
	reject "failed to build its indexes"

# The unit comes only from infra/setup-host.sh: here it is compared, never installed.
cmp -s "$DST/infra/systemd/$UNIT.service" "/etc/systemd/system/$UNIT.service" ||
	echo "warning: $UNIT.service differs from the installed unit: run infra/setup-host.sh from an admin login to install it" >&2

healthy() {
	for _ in $(seq 1 20); do
		curl -fsS --max-time 3 http://127.0.0.1:4500/healthz >/dev/null && return 0
		sleep 1
	done
	return 1
}

prev="$(readlink -f "$ROOT/current" 2>/dev/null || true)"
echo "== switch to $ID"
ln -sfn "$DST" "$ROOT/current.next"
mv -T "$ROOT/current.next" "$ROOT/current"
# The unit's working directory and script go through `current`, so a restart picks up the new release.
if systemctl restart "$UNIT" && healthy; then
	echo "healthz ok: auth.hoandat.com now runs $ID"
	ls -1dt "$ROOT"/releases/*/ | tail -n +6 | xargs -r rm -rf
	exit 0
fi

journalctl -u "$UNIT" -n 40 --no-pager || true
if [ -n "$prev" ] && [ -d "$prev" ] && [ "$prev" != "$DST" ]; then
	echo "release $ID failed: switching back to $(basename "$prev")" >&2
	ln -sfn "$prev" "$ROOT/current.next"
	mv -T "$ROOT/current.next" "$ROOT/current"
	systemctl restart "$UNIT" || true
fi
if healthy; then echo "previous version is back and healthy" >&2; else echo "previous version is not healthy either" >&2; fi
exit 1
