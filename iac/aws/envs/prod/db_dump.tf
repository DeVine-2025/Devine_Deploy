resource "aws_s3_bucket" "db_backup" {
  bucket = "devine-prod-db-backup"
}

resource "aws_s3_bucket_public_access_block" "db_backup" {
  bucket                  = aws_s3_bucket.db_backup.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "db_backup" {
  bucket = aws_s3_bucket.db_backup.id

  rule {
    id     = "expire"
    status = "Enabled"
    filter {}
    expiration {
      days = 7
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

data "aws_vpc" "prod" {
  filter {
    name   = "tag:Name"
    values = ["devine-vpc-prod"]
  }
}

# CloudFormation 소유 라우트 테이블이라 테이블은 건드리지 않고 엔드포인트 연결만 만든다
data "aws_route_table" "private" {
  filter {
    name   = "tag:Name"
    values = ["devine-private-rt-prod"]
  }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = data.aws_vpc.prod.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  tags              = { Name = "devine-prod-s3" }

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = "*"
      Action    = ["s3:PutObject", "s3:GetObject", "s3:ListBucket"]
      Resource  = [aws_s3_bucket.db_backup.arn, "${aws_s3_bucket.db_backup.arn}/*"]
    }]
  })
}

resource "aws_vpc_endpoint_route_table_association" "s3_private" {
  vpc_endpoint_id = aws_vpc_endpoint.s3.id
  route_table_id  = data.aws_route_table.private.id
}

resource "aws_iam_role" "db_backup" {
  name = "devine-prod-db-backup"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "db_backup" {
  name = "put-db-dump"
  role = aws_iam_role.db_backup.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:PutObject"
      Resource = "${aws_s3_bucket.db_backup.arn}/db/*"
    }]
  })
}

# DB 인스턴스는 Terraform 밖이라 연결은 CLI associate-iam-instance-profile로 한 번 한다
resource "aws_iam_instance_profile" "db_backup" {
  name = "devine-prod-db-backup"
  role = aws_iam_role.db_backup.name
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "backup_check" {
  name = "devine-prod-backup-check"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:DeVine-2025/Devine_Deploy:ref:refs/heads/main"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "backup_check" {
  name = "check-latest-dump"
  role = aws_iam_role.backup_check.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = aws_s3_bucket.db_backup.arn
        Condition = { StringLike = { "s3:prefix" = ["db/*", "restore-check/ok/*"] } }
      },
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = aws_sns_topic.alerts.arn
      },
    ]
  })
}

output "backup_check_role_arn" {
  value = aws_iam_role.backup_check.arn
}

output "alert_topic_arn" {
  value = aws_sns_topic.alerts.arn
}
