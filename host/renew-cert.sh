#!/bin/bash
# Renew the Let's Encrypt certificate (HTTP-01, certbot standalone on port 80)
# and restart Headwind only if the certificate changed: the hmdm container
# builds its Java keystore from the PEM files when it starts.
# Run by hmdm-cert-renew.timer. certbot only renews within 30 days of expiry.
#
#   sudo bash /opt/nme-headwind/host/renew-cert.sh           # renew if due
#   sudo bash /opt/nme-headwind/host/renew-cert.sh --issue   # first issue (no cert copied from the droplet)
set -euo pipefail

set -a
. /etc/nme-headwind/env
set +a
cd /srv/hmdm
set -a
. ./.env
set +a

CERTBOT_IMAGE="certbot/certbot:v5.8.0"
live="volumes/letsencrypt/live/${BASE_DOMAIN}/fullchain.pem"

before="$(sha256sum "$live" 2>/dev/null | cut -d' ' -f1 || true)"

if [[ "${1:-}" == "--issue" ]]; then
  args=(certonly --non-interactive --agree-tos -m "$ADMIN_EMAIL" --standalone -d "$BASE_DOMAIN")
else
  args=(renew --non-interactive --standalone)
fi

docker run --rm --name hmdm-certbot \
  -p 80:80 \
  -v "$PWD/volumes/letsencrypt:/etc/letsencrypt" \
  "$CERTBOT_IMAGE" "${args[@]}"

after="$(sha256sum "$live" | cut -d' ' -f1)"

if [[ "$before" != "$after" ]]; then
  echo "Certificate changed; restarting hmdm to rebuild its keystore"
  docker compose restart hmdm
else
  echo "Certificate unchanged"
fi

openssl x509 -in "$live" -noout -enddate
