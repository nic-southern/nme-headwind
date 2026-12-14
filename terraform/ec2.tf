# Ubuntu 24.04 LTS (amd64) from Canonical's public SSM parameter. The AMI is
# read at first apply and then ignored, so a newer AMI never replaces the
# running host; OS patches come from unattended-upgrades + Patch Manager.
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_instance" "mdm" {
  ami                     = data.aws_ssm_parameter.ubuntu.value
  instance_type           = var.instance_type
  subnet_id               = aws_subnet.public.id
  vpc_security_group_ids  = [aws_security_group.mdm.id]
  iam_instance_profile    = aws_iam_instance_profile.instance.name
  disable_api_termination = var.termination_protection
  monitoring              = false

  # No key pair: shell access is SSM Session Manager only.

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1          # containers cannot reach IMDS
    http_endpoint               = "enabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true
    tags = {
      Name     = "${local.name}-root"
      Snapshot = local.name
    }
  }

  user_data = templatefile("${path.module}/user-data.sh.tftpl", {
    bucket = aws_s3_bucket.this.id
    region = var.region
    domain = var.domain
  })

  tags = {
    Name          = local.name
    "Patch Group" = local.name
  }

  lifecycle {
    # Never replace or stop the host because the AMI or bootstrap script changed.
    ignore_changes = [ami, user_data]
  }

  # First boot needs outbound access (apt, snap, S3, SSM) and the config/
  # files in S3. Without the egress rule the bootstrap fails silently.
  depends_on = [
    aws_s3_object.config,
    aws_iam_role_policy.instance_s3,
    aws_vpc_security_group_egress_rule.all,
    aws_route_table_association.public,
  ]
}

resource "aws_eip" "mdm" {
  domain = "vpc"
  tags   = { Name = local.name }

  lifecycle {
    # DNS for the whole tablet fleet points here.
    prevent_destroy = true
  }
}

resource "aws_eip_association" "mdm" {
  instance_id   = aws_instance.mdm.id
  allocation_id = aws_eip.mdm.id
}
