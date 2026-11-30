#!/bin/bash
# Activates an auth-next release uploaded to /var/www/hoandat-auth/ci-incoming/<release-id> (by CI as
# `hoandat-auth-deploy`, or by infra/deploy.sh). Installed as root at /usr/local/sbin/hoandat-auth-activate-incoming;
# `hoandat-auth-deploy` may run only this command through sudo (infra/setup-deploy-user.sh).
#   hoandat-auth-activate-incoming <release-id>
# One activation at a time (flock). Root never works in a tree another user can still touch:
#   - /var/www/hoandat-auth itself must be root:root and closed to group and world writes;
#   - the upload is read by `hoandat-auth-deploy` itself (tar, at most 2 GiB and 10 minutes) and unpacked by root
#     into a fresh root-only directory under releases/; links, hard links, special files or a missing part reject it;
#   - production dependencies install as the app user `hoandat-auth` in its own scratch copy, through a transient
#     systemd unit (every process it leaves is killed, at the latest after 15 minutes); the app user's archive is
#     unpacked by root into another empty root-only directory and only its node_modules moves into the release, whose
#     links must stay inside the release;
#   - the release must then be root-owned with no group or world write and no setuid or setgid bit before anything
#     uses it; the indexes build from it as the app user while the running release still serves (a failure up to
#     here changes nothing).
# Refused while the unit is disabled or pm2 still has a `hoandat-auth` process: either would keep port 4500 from
# the new release. Then `current` points to it, the unit restarts and within 20 s /healthz must answer from the
# unit's own process running from that release; otherwise the previous release comes back and the script exits 1.
# .env, secrets/ and backups/ stay in /var/www/hoandat-auth, outside the releases. Keeps the 5 newest releases by
# release ID (the IDs start with the UTC time), and never removes the one `current` points to or the one it replaced.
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
# Bounds on what another user sends root: archive size, and time for each copy and for the install.
MAX_TAR_BYTES=$((2 * 1024 * 1024 * 1024))
COPY_TIMEOUT=600
INSTALL_TIMEOUT=15min
ID_PATTERN='^[0-9]{8}-[0-9]{6}-[0-9a-f]{12}$'
ID="${1:?usage: hoandat-auth-activate-incoming <release-id>}"
[[ "$ID" =~ $ID_PATTERN ]] || { echo "bad release id" >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
# Until infra/setup-host.sh has installed the unit, the upload stays where it is.
[ -f "/etc/systemd/system/$UNIT.service" ] || { echo "no $UNIT.service: run infra/setup-host.sh from an admin login first" >&2; exit 1; }
cd /
umask 022
# Every path below is decided under ROOT: if another user owned it or could write it, it could swap releases/,
# current or ci-incoming for links of its own. setup-host.sh makes it root:root.
[ -d "$ROOT" ] && [ ! -L "$ROOT" ] && [ "$(stat -c %u:%g "$ROOT")" = 0:0 ] && [ -z "$(find "$ROOT" -maxdepth 0 -perm /022)" ] ||
	{ echo "$ROOT must be a root:root directory without group or world write: run infra/setup-host.sh from an admin login" >&2; exit 1; }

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
DEPS=""
cleanup() {
	rm -rf "$SRC"
	[ -z "$NEW" ] || rm -rf "$NEW"
	[ -z "$SCRATCH" ] || rm -rf "$SCRATCH"
	[ -z "$DEPS" ] || rm -rf "$DEPS"
}
trap cleanup EXIT
reject() {
	echo "incoming release $ID $1" >&2
	exit 2
}

# Passes at most MAX_TAR_BYTES of stdin on, and fails when anything follows them.
capped() {
	head -c "$MAX_TAR_BYTES" || return 1
	[ "$(head -c 1 | wc -c)" -eq 0 ] || { echo "the archive is larger than $MAX_TAR_BYTES bytes" >&2; return 1; }
}

# Copies <src> into the empty root-only directory <dest>, reading as <user>: a link in <src> only reaches what that
# user reads anyway. GNU tar refuses members with `..`, strips a leading `/` and defers symlinks that leave the tree,
# so no regular member is written through a symlink; a hard link member, though, can still name a file outside the
# tree, which is why every caller refuses any file with more than one name before root changes a mode or reads it.
# The lock (fd 9) is not handed to the other user.
copy_as() {
	local user="$1" src="$2" dest="$3"
	shift 3
	timeout "$COPY_TIMEOUT" runuser -u "$user" -- tar -C "$src" -cf - "${@:-.}" 9>&- | capped |
		timeout "$COPY_TIMEOUT" tar -C "$dest" -xf - --no-same-owner --no-same-permissions --no-overwrite-dir
}

# Copy, never move: the deploy user could still hold a handle inside the upload.
copy_as "$DEPLOY_USER" "$SRC" "$NEW" || reject "could not be copied"
[ -z "$(find "$NEW" \( ! -type f ! -type d -o -type f -links +1 \) -print -quit)" ] ||
	reject "has links, hard links or special files"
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
tar -C "$NEW" -cf - . | timeout "$COPY_TIMEOUT" runuser -u "$APP_USER" -- tar -C "$SCRATCH/app" -xf - --no-same-permissions 9>&- ||
	reject "could not be copied for the install"
# Packages are copied from the store, not hard-linked: the tree that comes back must have one name per file.
systemd-run --quiet --uid="$APP_USER" --gid="$APP_USER" --wait --pipe --collect \
	-p PrivateTmp=yes -p NoNewPrivileges=yes -p RuntimeMaxSec="$INSTALL_TIMEOUT" --working-directory="$SCRATCH/app" \
	-E HOME="$SCRATCH/home" -E npm_config_cache="$SCRATCH/home/npm" -E PATH="$NODE_BIN:/usr/bin:/bin" \
	-E MONGOMS_DISABLE_POSTINSTALL=1 -- \
	"$NODE_BIN/npx" --yes "pnpm@$PNPM_VERSION" install --prod --frozen-lockfile --package-import-method=copy --reporter=silent </dev/null 9>&- ||
	reject "failed to install its production dependencies"
# Whatever the app user's archive holds is unpacked into an empty directory of root's; only node_modules moves on.
DEPS="$(mktemp -d "$ROOT/releases/.activate.XXXXXXXX")"
copy_as "$APP_USER" "$SCRATCH/app" "$DEPS" node_modules || reject "could not take its dependencies back"
rm -rf "$SCRATCH"
SCRATCH=""
[ -d "$DEPS/node_modules" ] && [ ! -L "$DEPS/node_modules" ] || reject "has no node_modules after the install"
mv -T "$DEPS/node_modules" "$NEW/node_modules"
rm -rf "$DEPS"
DEPS=""
# pnpm links packages with relative links inside node_modules; nothing else may be a link, and none may leave.
[ -z "$(find "$NEW" \( ! -type f ! -type d ! -type l -o -type f -links +1 \) -print -quit)" ] ||
	reject "has hard links or special files after the install"
[ -z "$(find "$NEW" -type l ! -path "$NEW/node_modules/*" -print -quit)" ] || reject "has links outside node_modules"
[ -z "$(find "$NEW" -type l -lname '/*' -print -quit)" ] || reject "has absolute links in node_modules"
real="$(realpath -e -- "$NEW")" || reject "could not resolve its own path"
while IFS= read -r -d '' link; do
	target="$(realpath -m -- "$link")" || reject "has a link that does not resolve: ${link#"$NEW"/}"
	case "$target" in
		"$real"/*) ;;
		*) reject "has a link in node_modules that leaves the release: ${link#"$NEW"/}" ;;
	esac
done < <(find "$NEW" -type l -print0)
# A listing cut short would leave links unchecked.
wait "$!" || reject "could not list its links"

# Readable by the app user, by nobody else; only root may change it, and nothing runs with another identity.
chown -R root:"$APP_USER" "$NEW"
chmod -R u=rwX,g=rX,o=,ug-s "$NEW"
chmod 750 "$NEW"
bad="$(find "$NEW" \( ! -user root -o \( ! -type l -perm /022 \) -o \( ! -type l -perm /6000 \) \) -print -quit)"
[ -z "$bad" ] || reject "is not root-owned, closed to writes and free of setuid and setgid: $bad"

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

# Keeps the 5 newest releases by ID (never mtime, which a copy or a touch changes); the given IDs (the release now
# current and the one it replaced) are never removed.
prune_releases() {
	local id
	find "$ROOT/releases" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | { grep -E "$ID_PATTERN" || true; } | sort -r | tail -n +6 |
		while IFS= read -r id; do
			[ "$id" = "$1" ] || [ "$id" = "$2" ] || rm -rf -- "${ROOT:?}/releases/$id"
		done
}

prev="$(readlink -f "$ROOT/current" 2>/dev/null || true)"
echo "== switch to $ID"
ln -sfn "$DST" "$ROOT/current.next"
mv -T "$ROOT/current.next" "$ROOT/current"
# The unit's working directory and script go through `current`, so a restart picks up the new release.
if systemctl restart "$UNIT" 9>&- && healthy "$DST"; then
	echo "healthz ok: auth.hoandat.com now runs $ID"
	prune_releases "$ID" "$(basename "${prev:-none}")"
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
