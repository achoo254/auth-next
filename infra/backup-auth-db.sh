#!/bin/bash
# Daily dump of the `auth` database, kept for 14 days.
# Cron (root): 30 2 * * * /var/www/hoandat-auth/infra/backup-auth-db.sh >> /var/log/hoandat-auth-backup.log 2>&1
set -euo pipefail
# cron's PATH has no sbin; runuser lives there.
PATH="$PATH:/usr/sbin:/sbin"
cd /var/www/hoandat-auth
umask 077
STAMP="$(date +%Y%m%d-%H%M%S)"
# .env belongs to the app user `hoandat-auth`, so root never opens it: the app user reads it (whatever the path has
# become, that reaches only what the app user reads anyway), within 10 s. Only the first MONGO_URL line counts, and it
# must fit in the quoted YAML value below.
url="$(timeout 10 runuser -u hoandat-auth -- cat .env | awk 'sub(/^MONGO_URL=/, "") && !seen++')"
[[ -n "$url" && "$url" != *[\"\\]* ]] || { echo "$(date -Is) backup failed: no usable MONGO_URL in .env" >&2; exit 1; }
# The URI holds the password, so it goes in a private config file, not argv.
CONFIG="$(mktemp)"
trap 'rm -f "$CONFIG"' EXIT
printf 'uri: "%s"\n' "$url" > "$CONFIG"
mongodump --quiet --config="$CONFIG" --archive="backups/auth-$STAMP.archive.gz" --gzip
find backups -name 'auth-*.archive.gz' -mtime +14 -delete
echo "$(date -Is) backup auth-$STAMP ok"
