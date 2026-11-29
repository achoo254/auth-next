#!/bin/bash
# Activates an auth-next release uploaded to /var/www/hoandat-auth/ci-incoming/<release-id> (by CI as
# `hoandat-auth-deploy`, or by infra/deploy.sh). Installed as root at /usr/local/sbin/hoandat-auth-activate-incoming;
# `hoandat-auth-deploy` may run only this command through sudo (infra/setup-deploy-user.sh).
#   hoandat-auth-activate-incoming <release-id>
# One activation at a time (flock). Root never works in a tree another user can still touch:
#   - the upload is read by `hoandat-auth-deploy` itself (tar) and unpacked by root into a fresh root-only directory
#     under releases/; links, special files or a missing part reject it;
#   - production dependencies install as the app user `hoandat-auth` in its own scratch copy, through a transient
#     systemd unit (every process it leaves is killed); only node_modules comes back, read by the app user and
#     unpacked by root, and its links must stay inside the release;
#   - the release must then be root-owned with no group or world write before anything uses it; the indexes build
#     from it as the app user while the running release still serves (a failure up to here changes nothing).
# Refused while the unit is disabled or pm2 still has a `hoandat-auth` process: either would keep port 4500 from
# the new release. Then `current` points to it, the unit restarts and within 20 s /healthz must answer from the
# unit's own process running from that release; otherwise the previous release comes back and the script exits 1.
# .env, secrets/ and backups/ stay in /var/www/hoandat-auth, outside the releases. Keeps the 5 newest releases.
# The release never changes the host: the systemd unit and this script itself are installed only by
# infra/setup-host.sh from an admin login. A release whose unit differs from the installed one gets a warning, and
# its code is activated anyway.
set -euo pipefail
ROOT=/var/www/hoandat-auth
APP_USER=hoandat-auth
DEPLOY_USER=hoandat-auth-deploy
UNIT=hoandat-auth
PORT=4500
NODE_BIN=/opt/node22/bin
PNPM_VERSION=11.9.0
ID="${1:?usage: hoandat-auth-activate-incoming <release-id>}"
[[ "$ID" =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{12}$ ]] || { echo "bad release id" >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
# Until infra/setup-host.sh has installed the unit, the upload stays where it is.
[ -f "/etc/systemd/system/$UNIT.service" ] || { echo "no $UNIT.service: run infra/setup-host.sh from an admin login first" >&2; exit 1; }
cd /
umask 022

# One activation at a time: a CI deploy and a manual release from a dev machine may meet.
exec 9>/run/hoandat-auth-activate.lock
flock -w 600 9 || { echo "another activation still holds /run/hoandat-auth-activate.lock" >&2; exit 1; }

# A disabled unit or a pm2 process on the port would make the health check below answer for the wrong process.
systemctl is-enabled --quiet "$UNIT" ||
	{ echo "$UNIT.service is not enabled: run infra/setup-host.sh from an admin login" >&2; exit 1; }
# pm2 (root's nvm) still runs other apps on this host; `pm2 describe` lists a known process with its "script path".
pm2_has_process() {
	[ -s /root/.nvm/nvm.sh ] || return 1
	local out
	out="$(
		exec 9>&-
		export HOME=/root PATH="/usr/local/bin:$PATH"
		set +eu
		# shellcheck disable=SC1091
		source /root/.nvm/nvm.sh >/dev/null 2>&1
		command -v pm2 >/dev/null || exit 0
		pm2 describe "$UNIT" 2>&1
	)" || true
	[[ "$out" == *"script path"* ]]
}
if pm2_has_process; then
	echo "pm2 still has a process $UNIT: remove it from an admin login (pm2 delete $UNIT && pm2 save), then deploy again" >&2
	exit 1
fi

SRC="$ROOT/ci-incoming/$ID"
DST="$ROOT/releases/$ID"
[ ! -e "$DST" ] || { echo "release $ID already exists" >&2; exit 2; }
[ -d "$SRC" ] && [ ! -L "$SRC" ] || { echo "incoming release $ID missing" >&2; exit 2; }
install -d -m 750 -o root -g "$APP_USER" "$ROOT/releases"
# Leftovers of an activation that was killed; only this script creates them, under the lock.
rm -rf "$ROOT"/releases/.activate.* "$ROOT"/.deps.*

NEW="$(mktemp -d "$ROOT/releases/.activate.XXXXXXXX")"
SCRATCH=""
cleanup() {
	rm -rf "$SRC"
	[ -z "$NEW" ] || rm -rf "$NEW"
	[ -z "$SCRATCH" ] || rm -rf "$SCRATCH"
}
trap cleanup EXIT
reject() {
	echo "incoming release $ID $1" >&2
	exit 2
}

# Copy, never move: the deploy user could still hold a handle inside the upload. tar reads with that user's rights
# (a link it planted only reaches what it can read anyway); root unpacks into its own directory and GNU tar defers
# links that point outside it.
runuser -u "$DEPLOY_USER" -- tar -C "$SRC" -cf - . 9>&- |
	tar -C "$NEW" -xf - --no-same-owner --no-same-permissions --no-overwrite-dir ||
	reject "could not be copied"
[ -z "$(find "$NEW" ! -type f ! -type d -print -quit)" ] || reject "has links or special files"
for part in dist/server.mjs dist/create-indexes.mjs package.json pnpm-lock.yaml static brand infra/systemd/$UNIT.service; do
	[ -e "$NEW/$part" ] || reject "has no $part"
done
rm -rf "$NEW/node_modules"
chown -R root:root "$NEW"
chmod -R u=rwX,go=rX "$NEW"
chmod 700 "$NEW"

echo "== production dependencies (the running release keeps serving)"
# The install scripts of the dependencies run as the app user, which runs this code anyway, in a scratch copy it owns
# with a throwaway home. The transient unit ends every process the install leaves behind and gets no lock fd.
SCRATCH="$(mktemp -d "$ROOT/.deps.XXXXXXXX")"
chown "$APP_USER:$APP_USER" "$SCRATCH"
runuser -u "$APP_USER" -- mkdir "$SCRATCH/app" "$SCRATCH/home" 9>&-
tar -C "$NEW" -cf - . | runuser -u "$APP_USER" -- tar -C "$SCRATCH/app" -xf - --no-same-permissions 9>&- ||
	reject "could not be copied for the install"
systemd-run --quiet --uid="$APP_USER" --gid="$APP_USER" --wait --pipe --collect \
	-p PrivateTmp=yes -p NoNewPrivileges=yes --working-directory="$SCRATCH/app" \
	-E HOME="$SCRATCH/home" -E npm_config_cache="$SCRATCH/home/npm" -E PATH="$NODE_BIN:/usr/bin:/bin" \
	-E MONGOMS_DISABLE_POSTINSTALL=1 -- \
	"$NODE_BIN/npx" --yes "pnpm@$PNPM_VERSION" install --prod --frozen-lockfile --reporter=silent </dev/null 9>&- ||
	reject "failed to install its production dependencies"
runuser -u "$APP_USER" -- tar -C "$SCRATCH/app" -cf - node_modules 9>&- |
	tar -C "$NEW" -xf - --no-same-owner --no-same-permissions --no-overwrite-dir ||
	reject "could not take its dependencies back"
rm -rf "$SCRATCH"
SCRATCH=""
[ -d "$NEW/node_modules" ] && [ ! -L "$NEW/node_modules" ] || reject "has no node_modules after the install"
# pnpm links packages with relative links inside node_modules; nothing else may be a link, and none may leave.
[ -z "$(find "$NEW" ! -type f ! -type d ! -type l -print -quit)" ] || reject "has special files after the install"
[ -z "$(find "$NEW" -type l ! -path "$NEW/node_modules/*" -print -quit)" ] || reject "has links outside node_modules"
[ -z "$(find "$NEW" -type l -lname '/*' -print -quit)" ] || reject "has absolute links in node_modules"
outside="$(find "$NEW" -type l -print0 | xargs -0 -r realpath -m -z -- | tr '\0' '\n' | awk -v p="$NEW/" 'index($0, p) != 1 { print; exit }' || true)"
[ -z "$outside" ] || reject "has a link in node_modules that leaves the release: $outside"

# Readable by the app user, by nobody else; only root may change it.
chown -R root:"$APP_USER" "$NEW"
chmod -R u=rwX,g=rX,o= "$NEW"
chmod 750 "$NEW"
bad="$(find "$NEW" \( ! -user root -o \( ! -type l -perm /022 \) \) -print -quit)"
[ -z "$bad" ] || reject "is not root-owned and closed to writes: $bad"

echo "== indexes (the running release keeps serving)"
systemd-run --quiet --uid="$APP_USER" --gid="$APP_USER" --wait --pipe --collect \
	-p PrivateTmp=yes -p NoNewPrivileges=yes --working-directory="$NEW" -E PATH="$NODE_BIN:/usr/bin:/bin" -- \
	"$NODE_BIN/node" --env-file="$ROOT/.env" dist/create-indexes.mjs </dev/null 9>&- ||
	reject "failed to build its indexes"

# The unit comes only from infra/setup-host.sh: here it is compared, never installed.
cmp -s "$NEW/infra/systemd/$UNIT.service" "/etc/systemd/system/$UNIT.service" ||
	echo "warning: $UNIT.service differs from the installed unit: run infra/setup-host.sh from an admin login to install it" >&2

mv -T "$NEW" "$DST"
NEW=""

# Healthy means /healthz answers and the process listening on the port is the unit's main process, running from the
# given release (its working directory is `current`, resolved when it started).
serves_release() {
	local pid want
	pid="$(systemctl show -p MainPID --value "$UNIT")"
	[ -n "$pid" ] && [ "$pid" != 0 ] || return 1
	want="$(readlink -f "$1")"
	[ "$(readlink -f "/proc/$pid/cwd" 2>/dev/null)" = "$want" ] || return 1
	[ "$(ss -ltnp "sport = :$PORT" | grep -c "pid=$pid,")" -gt 0 ]
}
healthy() {
	for _ in $(seq 1 20); do
		curl -fsS --max-time 3 "http://127.0.0.1:$PORT/healthz" >/dev/null && serves_release "$1" && return 0
		sleep 1
	done
	return 1
}

prev="$(readlink -f "$ROOT/current" 2>/dev/null || true)"
echo "== switch to $ID"
ln -sfn "$DST" "$ROOT/current.next"
mv -T "$ROOT/current.next" "$ROOT/current"
# The unit's working directory and script go through `current`, so a restart picks up the new release.
if systemctl restart "$UNIT" 9>&- && healthy "$DST"; then
	echo "healthz ok: auth.hoandat.com now runs $ID"
	ls -1dt "$ROOT"/releases/*/ | tail -n +6 | xargs -r rm -rf
	exit 0
fi

journalctl -u "$UNIT" -n 40 --no-pager || true
if [ -n "$prev" ] && [ -d "$prev" ] && [ "$prev" != "$(readlink -f "$DST")" ]; then
	echo "release $ID failed: switching back to $(basename "$prev")" >&2
	ln -sfn "$prev" "$ROOT/current.next"
	mv -T "$ROOT/current.next" "$ROOT/current"
	systemctl restart "$UNIT" 9>&- || true
	if healthy "$prev"; then echo "previous version is back and healthy" >&2; else echo "previous version is not healthy either" >&2; fi
fi
exit 1
