# Instance role: SSM (Session Manager, Patch Manager, Run Command) plus
# narrow S3 access to the MDM bucket.

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name               = "${local.name}-instance"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "instance_s3" {
  statement {
    sid       = "ListOwnPrefixes"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.this.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["config/*", "migration/*", "pg/*", "config/", "migration/", "pg/"]
    }
  }

  statement {
    sid       = "ReadConfigAndMigration"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.this.arn}/config/*", "${aws_s3_bucket.this.arn}/migration/*", "${aws_s3_bucket.this.arn}/pg/*"]
  }

  # Backups: the host can add dumps but has no s3:DeleteObject. Dump names
  # carry a timestamp, so a new dump never replaces an old one.
  statement {
    sid       = "WriteBackups"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.this.arn}/pg/*"]
  }
}

resource "aws_iam_role_policy" "instance_s3" {
  name   = "s3-${local.name}"
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.instance_s3.json
}

resource "aws_iam_instance_profile" "instance" {
  name = "${local.name}-instance"
  role = aws_iam_role.instance.name
}

# Data Lifecycle Manager service role for the daily EBS snapshots.
data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  name               = "${local.name}-dlm"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}
