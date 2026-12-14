#!/bin/bash
# Restore a droplet export bundle (scripts/export-from-droplet.sh) onto this
# host and start Headwind on Postgres 16.
#
#   sudo bash /opt/nme-headwind/host/restore.sh <bundle-name>             # first restore
#   sudo bash /opt/nme-headwind/host/restore.sh <bundle-name> --replace   # re-restore (cutover)
#
# --replace stops the stack and moves the current data to /srv/hmdm-prev-<ts>
# (nothing is deleted).
set -euo pipefail

name="${1:?Usage: restore.sh <bundle-name> [--replace]}"
replace=0
if [[ "${2:-}" == "--replace" ]]; then replace=1; fi

set -a
. /etc/nme-headwind/env
set +a
AWS=/snap/bin/aws
DATA=/srv/hmdm
ts="$(date -u +%Y%m%dT%H%M%SZ)"

work="$(mktemp -d /var/tmp/hmdm-restore.XXXXXX)"
trap 'rm -rf "$work"' EXIT

echo ">>> Downloading migration/${name}"
"$AWS" s3 cp --only-show-errors "s3://${BUCKET}/migration/${name}" "$work/bundle.tar.gz"
mkdir "$work/x"
tar --numeric-owner -xzf "$work/bundle.tar.gz" -C "$work/x"
rm "$work/bundle.tar.gz"

for f in hmdm.dump counts.txt env harden/server.xml volumes/work volumes/webapps volumes/hmdm-config volumes/letsencrypt; do
  [[ -e "$work/x/$f" ]] || { echo "Bundle is missing $f" >&2; exit 1; }
done

bundle_domain="$(grep -E '^BASE_DOMAIN=' "$work/x/env" | cut -d= -f2-)"
if [[ "$bundle_domain" != "$BASE_DOMAIN" ]]; then
  echo "Bundle BASE_DOMAIN=$bundle_domain but this host expects $BASE_DOMAIN" >&2
  exit 1
fi

cd "$DATA"
if [[ -e volumes/db16 || -f .env ]]; then
  if ((!replace)); then
    echo "$DATA already has data. Re-run with --replace to move it aside." >&2
    exit 1
  fi
  echo ">>> Stopping the stack and moving current data to /srv/hmdm-prev-${ts}"
  docker compose down || true
  mkdir "/srv/hmdm-prev-${ts}"
  for p in .env volumes harden; do
    if [[ -e "$p" ]]; then mv "$p" "/srv/hmdm-prev-${ts}/"; fi
  done
fi

install -d -m 750 volumes harden
install -m 600 "$work/x/env" .env
# Never start with a forced reconfigure: it rewrites ROOT.xml and init files.
sed -i 's/^FORCE_RECONFIGURE=.*/FORCE_RECONFIGURE=/' .env
grep -q '^CATALINA_OPTS=' .env || echo 'CATALINA_OPTS="-Xms256m -Xmx768m -XX:+ExitOnOutOfMemoryError"' >>.env
install -m 644 "$work/x/harden/server.xml" harden/server.xml
for v in work webapps hmdm-config letsencrypt; do
  mv "$work/x/volumes/$v" "volumes/$v"
done

set -a
. ./.env
set +a

echo ">>> Starting Postgres 16"
docker compose pull --quiet
docker compose up -d postgresql
for _ in $(seq 1 60); do
  [[ "$(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q postgresql)")" == healthy ]] && break
  sleep 2
done

echo ">>> Restoring the Postgres 12 dump into Postgres 16"
docker compose exec -T postgresql pg_restore -U "$SQL_USER" -d "$SQL_BASE" --exit-on-error <"$work/x/hmdm.dump"
docker compose exec -T postgresql psql -U "$SQL_USER" -d "$SQL_BASE" -q -c 'ANALYZE'

echo ">>> Row counts (droplet vs here)"
fail=0
while read -r table expected; do
  got="$(docker compose exec -T postgresql psql -U "$SQL_USER" -d "$SQL_BASE" -At -c "select count(*) from ${table}" </dev/null)"
  printf '  %-22s droplet=%-6s aws=%s\n' "$table" "$expected" "$got"
  [[ "$got" == "$expected" ]] || fail=1
done <"$work/x/counts.txt"
if ((fail)); then
  echo "Row counts differ. Stack left with only Postgres running; investigate before starting hmdm." >&2
  exit 1
fi

echo ">>> Starting Headwind"
docker compose up -d hmdm
code=000
for _ in $(seq 1 90); do
  code="$(curl -sk -o /dev/null -w '%{http_code}' --resolve "${BASE_DOMAIN}:443:127.0.0.1" "https://${BASE_DOMAIN}/" || true)"
  [[ "$code" =~ ^(200|302)$ ]] && break
  sleep 2
done
echo "Panel answered HTTP ${code}"

bash /opt/nme-headwind/host/sync-config.sh --no-pull
docker compose ps
echo "Restore done. Remove the bundle from S3 once the move is final (it also expires after 14 days)."
