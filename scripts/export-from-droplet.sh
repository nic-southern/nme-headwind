#!/usr/bin/env bash
# Export Headwind MDM from the DigitalOcean droplet and upload the bundle to
# s3://<bucket>/migration/. Run on the operator's machine (needs root SSH to
# the droplet and AWS credentials for the target account). The droplet comes
# from --host or $MDM_DROPLET (e.g. root@203.0.113.10). Works from fish:
#
#   set -x MDM_DROPLET root@<droplet-ip>
#   bash scripts/export-from-droplet.sh --bucket (terraform -chdir=terraform output -raw bucket)
#   bash scripts/export-from-droplet.sh --bucket ... --final   # cutover: stops hmdm on the droplet first
#
# Without --final the droplet keeps running (rehearsal / test copy).
# With --final the droplet's hmdm container is left STOPPED so no device
# check-in is lost between the dump and DNS cutover. Rollback = start it again:
#   ssh $MDM_DROPLET 'cd /opt/hmdm-docker && docker compose start hmdm'
#
# Writes nothing on the droplet except a temporary bundle under /root, which
# is removed after download. A local copy stays in ~/nme-headwind-backups/.
set -euo pipefail

host="${MDM_DROPLET:-}"
remote_dir="/opt/hmdm-docker"
bucket=""
final=0
upload=1

while (($#)); do
  case "$1" in
    --host) host="$2"; shift 2 ;;
    --bucket) bucket="$2"; shift 2 ;;
    --final) final=1; shift ;;
    --no-upload) upload=0; shift ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "$host" ]]; then
  echo "Set MDM_DROPLET=root@<droplet-ip> or pass --host." >&2
  exit 2
fi

if ((upload)) && [[ -z "$bucket" ]]; then
  echo "Pass --bucket <name> (terraform output bucket), or --no-upload for a local backup only." >&2
  exit 2
fi

ts="$(date -u +%Y%m%dT%H%M%SZ)"
suffix=""
if ((final)); then suffix="-final"; fi
name="hmdm-export-${ts}${suffix}.tar.gz"
local_dir="${HOME}/nme-headwind-backups"
mkdir -p "$local_dir"

if ((final)); then
  echo ">>> FINAL export: hmdm on ${host} will be stopped and left stopped."
  read -r -p "Type 'stop' to continue: " answer
  [[ "$answer" == "stop" ]] || { echo "Aborted."; exit 1; }
fi

echo ">>> Building bundle on ${host}"
ssh -o BatchMode=yes "$host" bash -s -- "$remote_dir" "$name" "$final" <<'REMOTE'
set -euo pipefail
remote_dir="$1"; name="$2"; final="$3"
cd "$remote_dir"
if docker compose version >/dev/null 2>&1; then dc="docker compose"; else dc="docker-compose"; fi

set -a; . ./.env; set +a

if [[ "$final" == "1" ]]; then
  echo "Stopping hmdm (Postgres keeps running for the dump)"
  $dc stop hmdm </dev/null
fi

stage="$(mktemp -d /root/hmdm-export.XXXXXX)"
trap 'rm -rf "$stage"' EXIT

# Every docker command gets </dev/null: this script arrives on stdin, and
# "docker compose exec" would otherwise read (and eat) the rest of it.
$dc exec -T postgresql pg_dump -U "$SQL_USER" -d "$SQL_BASE" -Fc >"$stage/hmdm.dump" </dev/null

$dc exec -T postgresql psql -U "$SQL_USER" -d "$SQL_BASE" -At -F' ' -c "
  select 'devices', count(*) from devices
  union all select 'configurations', count(*) from configurations
  union all select 'applications', count(*) from applications
  union all select 'applicationversions', count(*) from applicationversions
  union all select 'users', count(*) from users" >"$stage/counts.txt" </dev/null

cp .env "$stage/env"
mkdir -p "$stage/harden"
if [[ -f harden/server.xml ]]; then
  cp harden/server.xml "$stage/harden/server.xml"
else
  echo "WARNING: harden/server.xml missing; exporting the image's server.xml" >&2
  docker cp "$($dc ps -aq hmdm </dev/null)":/usr/local/tomcat/conf/server.xml "$stage/harden/server.xml" </dev/null
fi

tar --numeric-owner -czf "/root/${name}" \
  -C "$stage" hmdm.dump counts.txt env harden \
  -C "$remote_dir" \
  --exclude='volumes/work/logs/*' \
  volumes/work volumes/webapps volumes/hmdm-config volumes/letsencrypt

sha256sum "/root/${name}" | cut -d' ' -f1 >"/root/${name}.sha256"
echo "Bundle: /root/${name} ($(du -h "/root/${name}" | cut -f1))"
cat "$stage/counts.txt"
REMOTE

echo ">>> Downloading to ${local_dir}/${name}"
scp -o BatchMode=yes "${host}:/root/${name}" "${host}:/root/${name}.sha256" "$local_dir/"
expected="$(cat "$local_dir/${name}.sha256")"
actual="$(sha256sum "$local_dir/${name}" | cut -d' ' -f1)"
[[ "$expected" == "$actual" ]] || { echo "Checksum mismatch after download" >&2; exit 1; }
ssh -o BatchMode=yes "$host" "rm -f /root/${name} /root/${name}.sha256"
chmod 600 "$local_dir/${name}"

if ((upload)); then
  echo ">>> Uploading to s3://${bucket}/migration/${name}"
  aws s3 cp --only-show-errors "$local_dir/${name}" "s3://${bucket}/migration/${name}"
fi

echo
echo "Done. Bundle name: ${name}"
echo "Restore on the AWS host (SSM session):"
replace_flag=""
if ((final)); then replace_flag=" --replace"; fi
echo "  sudo bash /opt/nme-headwind/host/restore.sh ${name}${replace_flag}"
