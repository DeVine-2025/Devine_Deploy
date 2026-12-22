resource "aws_vpc_ipv6_cidr_block_association" "prod" {
  vpc_id                           = data.aws_vpc.prod.id
  assign_generated_ipv6_cidr_block = true
}

resource "aws_egress_only_internet_gateway" "prod" {
  vpc_id = data.aws_vpc.prod.id
  tags   = { Name = "devine-prod-eigw" }
}

# 기존 DB 서브넷은 CloudFormation 소유라 건드리지 않고 검증 전용 서브넷을 따로 둔다
resource "aws_subnet" "restore_check" {
  vpc_id                          = data.aws_vpc.prod.id
  availability_zone               = "${var.region}a"
  cidr_block                      = "10.0.40.0/24"
  ipv6_cidr_block                 = cidrsubnet(aws_vpc_ipv6_cidr_block_association.prod.ipv6_cidr_block, 8, 64)
  assign_ipv6_address_on_creation = true
  tags                            = { Name = "devine-prod-restore-check-a" }
}

resource "aws_route_table" "restore_check" {
  vpc_id = data.aws_vpc.prod.id
  tags   = { Name = "devine-prod-restore-check-rt" }

  route {
    ipv6_cidr_block        = "::/0"
    egress_only_gateway_id = aws_egress_only_internet_gateway.prod.id
  }
}

resource "aws_route_table_association" "restore_check" {
  subnet_id      = aws_subnet.restore_check.id
  route_table_id = aws_route_table.restore_check.id
}

resource "aws_vpc_endpoint_route_table_association" "s3_restore_check" {
  vpc_endpoint_id = aws_vpc_endpoint.s3.id
  route_table_id  = aws_route_table.restore_check.id
}

resource "aws_security_group" "restore_check" {
  name        = "devine-prod-restore-check"
  description = "restore check instance, no inbound"
  vpc_id      = data.aws_vpc.prod.id
}

resource "aws_vpc_security_group_egress_rule" "restore_check_v4" {
  security_group_id = aws_security_group.restore_check.id
  description       = "S3 gateway endpoint"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
}

resource "aws_vpc_security_group_egress_rule" "restore_check_v6_https" {
  security_group_id = aws_security_group.restore_check.id
  description       = "Docker Hub"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv6         = "::/0"
}

resource "aws_vpc_security_group_egress_rule" "restore_check_v6_http" {
  security_group_id = aws_security_group.restore_check.id
  description       = "Ubuntu apt mirror"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv6         = "::/0"
}

resource "aws_iam_role" "restore_check_instance" {
  name = "devine-prod-restore-check-instance"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "restore_check_instance" {
  name = "read-dump-write-result"
  role = aws_iam_role.restore_check_instance.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = aws_s3_bucket.db_backup.arn
        Condition = { StringLike = { "s3:prefix" = ["db/*"] } }
      },
      {
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = "${aws_s3_bucket.db_backup.arn}/db/*"
      },
      {
        Effect   = "Allow"
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.db_backup.arn}/restore-check/*"
      },
    ]
  })
}

resource "aws_iam_instance_profile" "restore_check" {
  name = "devine-prod-restore-check"
  role = aws_iam_role.restore_check_instance.name
}

resource "aws_launch_template" "restore_check" {
  name                                 = "devine-prod-restore-check"
  image_id                             = "resolve:ssm:/aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id"
  instance_type                        = "t4g.micro"
  instance_initiated_shutdown_behavior = "terminate"
  user_data                            = filebase64("${path.module}/../../scripts/restore-check.sh")

  iam_instance_profile {
    name = aws_iam_instance_profile.restore_check.name
  }

  metadata_options {
    http_tokens            = "required"
    http_endpoint          = "enabled"
    instance_metadata_tags = "enabled"
  }

  network_interfaces {
    subnet_id                   = aws_subnet.restore_check.id
    security_groups             = [aws_security_group.restore_check.id]
    associate_public_ip_address = false
    ipv6_address_count          = 1
    delete_on_termination       = true
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 10
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "devine-prod-restore-check", Purpose = "restore-check" }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Purpose = "restore-check" }
  }
}

resource "aws_iam_role" "restore_check_runner" {
  name = "devine-prod-restore-check-runner"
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

locals {
  ec2_arn = "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}"
}

resource "aws_iam_role_policy" "restore_check_runner" {
  name = "run-restore-check"
  role = aws_iam_role.restore_check_runner.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "LaunchOnlyFromTemplate"
        Effect    = "Allow"
        Action    = "ec2:RunInstances"
        Resource  = ["${local.ec2_arn}:instance/*", "${local.ec2_arn}:volume/*", "${local.ec2_arn}:network-interface/*"]
        Condition = { ArnLike = { "ec2:LaunchTemplate" = aws_launch_template.restore_check.arn } }
      },
      {
        Sid       = "OnlySmallInstance"
        Effect    = "Deny"
        Action    = "ec2:RunInstances"
        Resource  = "${local.ec2_arn}:instance/*"
        Condition = { StringNotEquals = { "ec2:InstanceType" = "t4g.micro" } }
      },
      {
        Sid       = "OnlyCanonicalImage"
        Effect    = "Allow"
        Action    = "ec2:RunInstances"
        Resource  = "arn:aws:ec2:${var.region}::image/*"
        Condition = { StringEquals = { "ec2:Owner" = "amazon" } } # Canonical 공식 AMI도 별칭 amazon으로 평가된다
      },
      {
        Sid    = "LaunchResources"
        Effect = "Allow"
        Action = "ec2:RunInstances"
        Resource = [
          aws_launch_template.restore_check.arn,
          aws_subnet.restore_check.arn,
          aws_security_group.restore_check.arn,
        ]
      },
      {
        Sid       = "TagOnLaunch"
        Effect    = "Allow"
        Action    = "ec2:CreateTags"
        Resource  = ["${local.ec2_arn}:instance/*", "${local.ec2_arn}:volume/*", "${local.ec2_arn}:network-interface/*"]
        Condition = { StringEquals = { "ec2:CreateAction" = "RunInstances" } }
      },
      {
        Sid      = "ResolveAmi"
        Effect   = "Allow"
        Action   = "ssm:GetParameters"
        Resource = "arn:aws:ssm:${var.region}::parameter/aws/service/canonical/*"
      },
      {
        Sid      = "PassInstanceRole"
        Effect   = "Allow"
        Action   = "iam:PassRole"
        Resource = aws_iam_role.restore_check_instance.arn
      },
      {
        Sid      = "Describe"
        Effect   = "Allow"
        Action   = "ec2:DescribeInstances"
        Resource = "*"
      },
      {
        Sid       = "TerminateOnlyRestoreCheck"
        Effect    = "Allow"
        Action    = "ec2:TerminateInstances"
        Resource  = "${local.ec2_arn}:instance/*"
        Condition = { StringEquals = { "aws:ResourceTag/Purpose" = "restore-check" } }
      },
      {
        Sid       = "ReadResult"
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = aws_s3_bucket.db_backup.arn
        Condition = { StringLike = { "s3:prefix" = ["restore-check/*"] } }
      },
      {
        Sid      = "ReadResultObject"
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = "${aws_s3_bucket.db_backup.arn}/restore-check/*"
      },
      {
        Sid      = "Alert"
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = aws_sns_topic.alerts.arn
      },
    ]
  })
}

output "restore_check_runner_role_arn" {
  value = aws_iam_role.restore_check_runner.arn
}
