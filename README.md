# nme-headwind

Headwind MDM (Android tablet management for the Manatee floor tablets) on AWS,
kept separate from the Sirenia Terraform in `manatee-pulltabs`.

One EC2 t3a.small (x86; the `headwindmdm/hmdm` image is amd64-only) runs the
Headwind + Postgres 16 docker compose stack behind an Elastic IP at
`mdm.manateebingo.com`. No SSH: shell access is SSM Session Manager. About
$20/month.

| Path | What |
| --- | --- |
| `terraform/` | VPC, security group (443, 31000, 80 for ACME), instance + role, Elastic IP, S3 bucket, DLM snapshots, Patch Manager window |
| `stack/` | `docker-compose.yaml` installed at `/srv/hmdm` on the host; `env.example` documents `.env` |
| `host/` | Scripts and systemd timers on the host: config sync, restore, nightly pg_dump to S3, certificate renewal, SQL helper |
| `scripts/export-from-droplet.sh` | Run on Nic's machine: dumps the DigitalOcean droplet and uploads the bundle for `host/restore.sh` |
| `docs/RUNBOOK.md` | Migration steps (with approval gates), cutover, rollback and day-to-day operations |

Host and stack files reach the instance through S3: `terraform apply` uploads
them to `s3://nme-headwind-<account>/config/`, and `host/sync-config.sh` on the
instance installs them. Terraform never replaces the instance because the AMI
or bootstrap script changed.

```fish
terraform -chdir=terraform init
terraform -chdir=terraform plan
```

Plan doc: <https://claude.ai/artifact/YQPiviLY5BtAwJoMJSvyNS>
