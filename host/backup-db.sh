#!/bin/bash
# Nightly pg_dump of the hmdm database to s3://$BUCKET/pg/ (30-day lifecycle).
# Run by hmdm-backup.timer. Manual run: sudo systemctl start hmdm-backup
set -euo pipefail

set -a
. /etc/nme-headwind/env
set +a
AWS=/snap/bin/aws
cd /srv/hmdm

set -a
. ./.env
set +a

ts="$(date -u +%Y%m%dT%H%M%SZ)"
tmp="$(mktemp /var/tmp/hmdm-XXXXXX.dump)"
trap 'rm -f "$tmp"' EXIT

docker compose exec -T postgresql pg_dump -U "$SQL_USER" -d "$SQL_BASE" -Fc >"$tmp"

# A valid custom-format dump lists its table of contents.
docker compose exec -T postgresql pg_restore --list >/dev/null <"$tmp"

size="$(stat -c %s "$tmp")"
if (( size < 100000 )); then
  echo "Dump is only $size bytes; refusing to upload as a good backup" >&2
  exit 1
fi

"$AWS" s3 cp --only-show-errors "$tmp" "s3://${BUCKET}/pg/hmdm-${ts}.dump"
date -u +%FT%TZ >/var/lib/hmdm-last-backup
echo "Uploaded pg/hmdm-${ts}.dump (${size} bytes)"
