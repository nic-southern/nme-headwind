# Headwind MDM: DigitalOcean droplet → AWS runbook

Every step marked **APPROVAL** creates, changes or deletes something. Run it
only after the owner has said go for that step. Commands are for the fish
shell on the operator's machine, from the repo root, with AWS credentials for
the target account (us-east-1).

This repo is public. Account IDs, hostnames and IPs live only in gitignored
files (`terraform/terraform.tfvars`, `terraform/backend.tf`) and in your shell:

```fish
set -x MDM_DROPLET root@<droplet-ip>     # the current DigitalOcean host
set -x MDM_HOST <mdm-hostname>           # the panel hostname, e.g. mdm.example.com
```

| | Droplet (today) | AWS (target) |
| --- | --- | --- |
| Host | DigitalOcean droplet, Ubuntu 22.04 | EC2 t3a.small, Ubuntu 24.04, Elastic IP |
| Stack dir | `/opt/hmdm-docker` | `/srv/hmdm` (compose + `.env` + `volumes/`) |
| Postgres | 12-alpine (EOL), published on 127.0.0.1:5432 | 16-alpine, not published |
| Shell | `ssh root@…` | `aws ssm start-session` (no port 22, no key pair) |
| Restart policy | none | `unless-stopped` |
| Backups | none | nightly pg_dump → S3 (30 days) + daily EBS snapshot (7 kept) |
| TLS renewal | by hand | `hmdm-cert-renew.timer` (Mon/Thu 4:30 AM CT) |
| OS patches | by hand | unattended-upgrades daily + Patch Manager Tue 4 AM CT (reboots if needed) |

## 0. One-time setup on the operator's machine

```fish
paru -S --needed aws-session-manager-plugin   # for aws ssm start-session
aws sts get-caller-identity --query Account --output text
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
# set expected_account_id (the account above) and domain ($MDM_HOST)
```

Optional, to keep state in S3 instead of a local `terraform.tfstate`:

```fish
cp terraform/backend.tf.example terraform/backend.tf   # gitignored
aws s3 ls | grep -E "tfstate|terraform-state"        # put that bucket name in backend.tf
```

## 1. Back up the droplet — **APPROVAL** (plan step 1)

Take a DigitalOcean snapshot of the droplet (DO console → Droplet → Backups &
Snapshots → Take snapshot; it can be taken live).

Then a local copy of the database, `.env`, certificates and APK files. This
does not stop anything on the droplet:

```fish
bash scripts/export-from-droplet.sh --no-upload
ls -lh ~/nme-headwind-backups/
```

## 2. Clean up unused APKs — **APPROVAL** (plan step 2)

Done in the Headwind admin UI on the droplet before the move (see the plan for
which versions to keep). It shrinks the export bundle from ~5 GB to ~100 MB.
Re-run step 1's export afterwards if you want a post-cleanup local copy.

Plan step 3 (Cloudflare R2) is skipped: the APKs in use stay on the MDM host.

## 3. Create the AWS resources — **APPROVAL, ~$20/month** (plan steps 4–5)

```fish
terraform -chdir=terraform init
terraform -chdir=terraform plan -out=tfplan
terraform -chdir=terraform apply tfplan
```

Creates: a dedicated VPC + public subnet (no NAT), security group (443, 31000,
and 80 for Let's Encrypt renewals; no 22), instance role (SSM + this bucket
only), S3 bucket `nme-headwind-<account-id>`, the t3a.small with an encrypted
20 GB gp3 root volume, Elastic IP, DLM snapshot policy and the Patch Manager
window. First boot installs Docker, a 1 GB swap file, AWS CLI, the host scripts
and timers. It does **not** start Headwind.

Check the bootstrap finished (2–4 minutes after apply):

```fish
set IID (terraform -chdir=terraform output -raw instance_id)
aws ssm start-session --target $IID
# on the host:
sudo tail -n 5 /var/log/nme-headwind-bootstrap.log   # "Bootstrap done"
swapon --show; docker compose version; exit
```

## 4. Rehearsal copy and tests (plan steps 6–7)

Copy the droplet to AWS **without** stopping the droplet. Tablets keep using
the droplet; the AWS copy is throwaway and gets replaced at cutover.

```fish
set BUCKET (terraform -chdir=terraform output -raw bucket)
bash scripts/export-from-droplet.sh --bucket $BUCKET
# prints the bundle name, e.g. hmdm-export-20261215T150000Z.tar.gz
aws ssm start-session --target $IID
# on the host:
sudo bash /opt/nme-headwind/host/restore.sh hmdm-export-20261215T150000Z.tar.gz
```

`restore.sh` restores the Postgres 12 dump into Postgres 16, compares row
counts for devices, configurations, applications, applicationversions and
users against the droplet, and stops before starting Headwind if any differ.

Tests, from the operator's machine, by pointing only this PC at the Elastic IP:

```fish
set EIP (terraform -chdir=terraform output -raw elastic_ip)
echo "$EIP $MDM_HOST" | sudo tee -a /etc/hosts
```

- [ ] `https://$MDM_HOST` loads with a valid certificate (copied from the droplet) and admin login works
- [ ] Devices shows all 18 tablets, Applications and Configurations look right
- [ ] An APK in use downloads: `curl -sI https://$MDM_HOST/files/<file>.apk` → 200
- [ ] MQTT port is open: `nc -vz $EIP 31000`
- [ ] No Tomcat version on error pages: `curl -s https://$MDM_HOST/nope | grep -c Tomcat` → 0
- [ ] On the host: heap cap applied `sudo docker compose -f /srv/hmdm/docker-compose.yaml exec hmdm sh -c 'cat /proc/1/cmdline | tr "\0" " "' | grep -o Xmx768m`, and `free -m` leaves headroom
- [ ] On the host: `sudo systemctl start hmdm-backup && aws s3 ls s3://$BUCKET/pg/` (on the host, `BUCKET` is in `/etc/nme-headwind/env`)
- [ ] On the host: `systemctl list-timers 'hmdm-*'` shows both timers

Remove the hosts entry afterwards:

```fish
sudo sed -i "/$MDM_HOST/d" /etc/hosts
```

Do not change anything important in the AWS copy's admin UI: the cutover
replaces its data with a fresh export.

Before cutover, confirm MQTT push works on the droplet today (send a message
to one tablet from the panel), so a later push problem isn't blamed on AWS.

## 5. Cutover — **APPROVAL for the window** (plan step 8)

About 1 hour, outside site hours.

**A day ahead:** in Cloudflare, set the TTL of the MDM hostname's A
record to 60 seconds. Keep it **DNS only (grey cloud)**: MQTT on 31000 and the
origin's own Let's Encrypt certificate don't work through the proxy.

**In the window:**

1. Final export. This **stops hmdm on the droplet** (Postgres keeps running)
   and leaves it stopped, so no check-in is lost:
   ```fish
   bash scripts/export-from-droplet.sh --bucket $BUCKET --final
   ```
2. Replace the rehearsal data on AWS (the old data is moved to `/srv/hmdm-prev-<time>`, not deleted):
   ```fish
   aws ssm start-session --target $IID
   sudo bash /opt/nme-headwind/host/restore.sh hmdm-export-<time>-final.tar.gz --replace
   ```
3. In Cloudflare, point the MDM hostname's A record at `$EIP`.
4. Check from outside: `dig +short $MDM_HOST @1.1.1.1` shows `$EIP`,
   and the panel loads with a valid certificate.
5. Watch Devices → last online over 30–60 minutes. Every enrolled tablet should check in.
   Send a test push to one tablet.

**Rollback** (if tablets don't reconnect within the hour): point the A record
back to the droplet's IP, then start the droplet's Headwind:

```fish
ssh $MDM_DROPLET 'cd /opt/hmdm-docker && docker compose start hmdm'
```

The droplet is untouched apart from the stopped container. Changes made on AWS
after cutover would be lost on rollback.

**After cutover:**
- Raise the Cloudflare TTL back to Auto.
- APK publishing must not rely on SSH to the MDM host (there is none on
  AWS). Use the Headwind REST API; for one-off SQL, use an SSM session with
  `sudo /opt/nme-headwind/host/hmdm-sql.sh < file.sql`.
- Delete the bundles once happy: `aws s3 rm --recursive s3://$BUCKET/migration/`
  (they also expire after 14 days).

## 6. Decommission the droplet — **APPROVAL** (plan step 9)

After 2 weeks of clean running: take a final DO snapshot, destroy the droplet,
keep the snapshot 30 days, then delete it.

## Day-to-day

Shell: `aws ssm start-session --target (terraform -chdir=terraform output -raw instance_id)`

On the host (`cd /srv/hmdm` first):

| Task | Command |
| --- | --- |
| Status | `sudo docker compose ps` |
| Logs | `sudo docker compose logs --tail=200 hmdm` |
| Restart Headwind | `sudo docker compose restart hmdm` |
| Backup now | `sudo systemctl start hmdm-backup; journalctl -u hmdm-backup -n 20` |
| Cert check/renew | `sudo systemctl start hmdm-cert-renew; journalctl -u hmdm-cert-renew -n 20` |
| SQL | `sudo /opt/nme-headwind/host/hmdm-sql.sh` |

**Changing host or compose files:** edit them in this repo, then
`terraform -chdir=terraform apply` (uploads to `s3://…/config/`), then on the
host `sudo bash /opt/nme-headwind/host/sync-config.sh` and, for compose
changes, `cd /srv/hmdm && sudo docker compose up -d`.

**Upgrading Headwind or Postgres:** bump the image tag in
`stack/docker-compose.yaml`, take a backup first, apply as above. A Postgres
major upgrade needs a dump and restore, not just a tag change.

**Restore from a nightly dump:**

```sh
set -a; . /etc/nme-headwind/env; set +a
aws s3 ls s3://$BUCKET/pg/
aws s3 cp s3://$BUCKET/pg/hmdm-<time>.dump /var/tmp/hmdm.dump
cd /srv/hmdm && sudo docker compose stop hmdm
sudo docker compose exec -T postgresql pg_restore -U hmdm -d hmdm --clean --if-exists < /var/tmp/hmdm.dump
sudo docker compose start hmdm
```

**Whole-host loss:** restore the latest DLM snapshot to a new volume, or apply
Terraform to a fresh instance and restore the latest pg_dump plus the files
folder from a snapshot.
