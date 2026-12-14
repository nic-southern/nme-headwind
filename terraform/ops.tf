# --- Daily EBS snapshots (Data Lifecycle Manager) ---------------------------

resource "aws_dlm_lifecycle_policy" "daily" {
  description        = "${local.name} daily root volume snapshots"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags = {
      Snapshot = local.name
    }

    schedule {
      name      = "daily"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = [var.snapshot_time_utc]
      }

      retain_rule {
        count = var.snapshot_retain_count
      }

      tags_to_add = {
        SnapshotCreator = "dlm"
      }
    }
  }
}

# --- OS patching (SSM Patch Manager) ----------------------------------------
# Uses AWS's default Ubuntu patch baseline. The instance joins through its
# "Patch Group" tag. unattended-upgrades also installs security updates daily;
# this window adds the rest and reboots when a kernel or libc update needs it.

resource "aws_ssm_maintenance_window" "patch" {
  name              = "${local.name}-patch"
  description       = "Weekly OS patching for the Headwind MDM host, with reboot if needed"
  schedule          = var.patch_window_schedule
  schedule_timezone = var.patch_window_timezone
  duration          = 2
  cutoff            = 1
}

resource "aws_ssm_maintenance_window_target" "patch" {
  window_id     = aws_ssm_maintenance_window.patch.id
  name          = "${local.name}-host"
  resource_type = "INSTANCE"

  targets {
    key    = "tag:Patch Group"
    values = [local.name]
  }
}

resource "aws_ssm_maintenance_window_task" "patch" {
  window_id       = aws_ssm_maintenance_window.patch.id
  name            = "run-patch-baseline"
  task_type       = "RUN_COMMAND"
  task_arn        = "AWS-RunPatchBaseline"
  priority        = 1
  max_concurrency = "1"
  max_errors      = "1"

  targets {
    key    = "WindowTargetIds"
    values = [aws_ssm_maintenance_window_target.patch.id]
  }

  task_invocation_parameters {
    run_command_parameters {
      timeout_seconds = 3600
      parameter {
        name   = "Operation"
        values = ["Install"]
      }
      parameter {
        name   = "RebootOption"
        values = ["RebootIfNeeded"]
      }
    }
  }
}

# Daily patch compliance scan (no installs), so Patch Manager shows what is missing.
resource "aws_ssm_association" "patch_scan" {
  name                = "AWS-RunPatchBaseline"
  association_name    = "${local.name}-patch-scan"
  schedule_expression = "rate(1 day)"

  parameters = {
    Operation = "Scan"
  }

  targets {
    key    = "tag:Patch Group"
    values = [local.name]
  }
}
