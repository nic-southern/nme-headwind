#!/bin/bash
# Pull this repo's host + stack files from S3 (uploaded by terraform apply)
# and install them. Safe to re-run; it never touches /srv/hmdm/volumes or .env
# and never restarts the stack.
#
#   sudo bash /opt/nme-headwind/host/sync-config.sh            # pull, then install
#   sudo bash /opt/nme-headwind/host/sync-config.sh --no-pull  # install only
set -euo pipefail

set -a
. /etc/nme-headwind/env
set +a
AWS=/snap/bin/aws
SRC=/opt/nme-headwind
DATA=/srv/hmdm

if [[ "${1:-}" != "--no-pull" ]]; then
  "$AWS" s3 sync --only-show-errors --delete "s3://${BUCKET}/config/" "$SRC/"
fi

chmod 755 "$SRC"/host/*.sh

install -d -m 750 "$DATA" "$DATA/harden" "$DATA/volumes"
install -m 644 "$SRC/stack/docker-compose.yaml" "$DATA/docker-compose.yaml"

for unit in "$SRC"/host/systemd/*; do
  install -m 644 "$unit" "/etc/systemd/system/$(basename "$unit")"
done
systemctl daemon-reload

# Timers only make sense once the stack has been restored.
if [[ -f "$DATA/.env" ]]; then
  systemctl enable --now hmdm-backup.timer hmdm-cert-renew.timer
else
  echo "No $DATA/.env yet; backup and cert timers stay off until restore.sh runs."
fi

echo "Config installed. If docker-compose.yaml changed, apply it with:"
echo "  cd $DATA && sudo docker compose up -d"
