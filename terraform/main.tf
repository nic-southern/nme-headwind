terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Copy backend.tf.example to backend.tf to keep state in S3.
  # "terraform init -backend=false" is enough to validate.
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "nme-headwind"
      Environment = "production"
      ManagedBy   = "terraform"
      Repo        = "nic-southern/nme-headwind//terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  name   = "nme-headwind"
  bucket = "${local.name}-${data.aws_caller_identity.current.account_id}"
}

# Guard: refuse to plan against the wrong AWS account.
check "account" {
  assert {
    condition     = data.aws_caller_identity.current.account_id == var.expected_account_id
    error_message = "AWS credentials point at account ${data.aws_caller_identity.current.account_id}, expected ${var.expected_account_id}."
  }
}
