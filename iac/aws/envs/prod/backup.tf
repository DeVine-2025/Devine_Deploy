resource "aws_ec2_tag" "db_volume_backup" {
  resource_id = one([for d in data.aws_instance.db.root_block_device : d.volume_id])
  key         = "Backup"
  value       = "devine-db-daily"
}

resource "aws_iam_role" "dlm" {
  name = "devine-prod-dlm"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "dlm.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "db_daily" {
  description        = "devine prod DB volume daily snapshot"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { Backup = "devine-db-daily" }

    schedule {
      name = "daily-3"

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["18:00"] # UTC, 03:00 KST
      }

      retain_rule {
        count = 3
      }

      copy_tags = true
    }
  }
}
