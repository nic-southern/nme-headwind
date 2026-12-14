# One private bucket with three prefixes:
#   config/     host + compose files from this repo (Terraform uploads them, the host pulls them)
#   pg/         nightly pg_dump files (expire after var.backup_retention_days)
#   migration/  one-off droplet export bundle (expires after 14 days)

resource "aws_s3_bucket" "this" {
  bucket = local.bucket
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    id     = "expire-pg-dumps"
    status = "Enabled"
    filter {
      prefix = "pg/"
    }
    expiration {
      days = var.backup_retention_days
    }
  }

  rule {
    id     = "expire-migration-bundle"
    status = "Enabled"
    filter {
      prefix = "migration/"
    }
    expiration {
      days = 14
    }
  }

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 2
    }
  }
}

data "aws_iam_policy_document" "bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.this.arn,
      "${aws_s3_bucket.this.arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  bucket     = aws_s3_bucket.this.id
  policy     = data.aws_iam_policy_document.bucket.json
  depends_on = [aws_s3_bucket_public_access_block.this]
}

# Repo files the host needs. Edit them here, "terraform apply", then run
# host/sync-config.sh on the instance (see docs/RUNBOOK.md).
locals {
  repo_root = "${path.module}/.."
  config_files = toset(concat(
    [for f in fileset(local.repo_root, "stack/*") : f if !endswith(f, ".example")],
    tolist(fileset(local.repo_root, "host/*.sh")),
    tolist(fileset(local.repo_root, "host/systemd/*")),
  ))
}

resource "aws_s3_object" "config" {
  for_each = local.config_files

  bucket = aws_s3_bucket.this.id
  key    = "config/${each.value}"
  source = "${local.repo_root}/${each.value}"
  etag   = filemd5("${local.repo_root}/${each.value}")
}
