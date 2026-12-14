variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "expected_account_id" {
  description = "The plan fails if the credentials in use belong to another account. Set in terraform.tfvars (gitignored)."
  type        = string
}

variable "domain" {
  description = "Public hostname of the Headwind panel and MQTT endpoint. Set in terraform.tfvars (gitignored)."
  type        = string
}

variable "instance_type" {
  description = "x86 only: the headwindmdm/hmdm image is amd64-only, so no Graviton."
  type        = string
  default     = "t3a.small"
}

variable "root_volume_gb" {
  description = "gp3 root volume size. Holds OS, Docker images, Postgres and the APK files folder."
  type        = number
  default     = 20
}

variable "vpc_cidr" {
  description = "Dedicated VPC for the MDM host. Not peered with anything."
  type        = string
  default     = "10.91.0.0/24"
}

variable "availability_zone" {
  description = "AZ for the subnet and instance. t3a.small is offered in all us-east-1 AZs except use1-az3."
  type        = string
  default     = "us-east-1a"
}

variable "allow_http_for_acme" {
  description = <<-EOT
    Open port 80 so certbot can renew the Let's Encrypt certificate with the
    HTTP-01 challenge. Nothing listens on 80 except certbot during a renewal.
    Set false only if renewals move to DNS-01.
  EOT
  type        = bool
  default     = true
}

variable "patch_window_schedule" {
  description = "SSM maintenance window for OS patching with reboot, in patch_window_timezone."
  type        = string
  # Tuesdays 4:00 AM Central, outside site hours.
  default = "cron(0 4 ? * TUE *)"
}

variable "patch_window_timezone" {
  type    = string
  default = "America/Chicago"
}

variable "backup_retention_days" {
  description = "Days to keep nightly pg_dump files in S3."
  type        = number
  default     = 30
}

variable "snapshot_retain_count" {
  description = "Daily EBS snapshots kept by Data Lifecycle Manager."
  type        = number
  default     = 7
}

variable "snapshot_time_utc" {
  description = "Daily EBS snapshot start time (UTC, HH:MM). 09:00 UTC = 3 AM Central."
  type        = string
  default     = "09:00"
}

variable "termination_protection" {
  type    = bool
  default = true
}
