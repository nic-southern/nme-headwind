#!/bin/bash
# Run SQL against the hmdm database (replaces the droplet's
#   ssh root@mdm... 'cd /opt/hmdm-docker && docker compose exec -T postgresql psql ...'
# used by the manatee-pulltabs publish scripts).
#
# From an SSM session:   sudo /opt/nme-headwind/host/hmdm-sql.sh < file.sql
# From SSM Run Command:  /opt/nme-headwind/host/hmdm-sql.sh --b64 <base64 of the SQL>
set -euo pipefail
cd /srv/hmdm
set -a
. ./.env
set +a

if [[ "${1:-}" == "--b64" ]]; then
  sql="$(printf '%s' "${2:?--b64 needs an argument}" | base64 -d)"
  printf '%s\n' "$sql" | docker compose exec -T postgresql psql -U "$SQL_USER" -d "$SQL_BASE" -v ON_ERROR_STOP=1
else
  docker compose exec -T postgresql psql -U "$SQL_USER" -d "$SQL_BASE" -v ON_ERROR_STOP=1
fi
