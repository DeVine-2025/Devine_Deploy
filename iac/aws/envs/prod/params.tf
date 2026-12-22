locals {
  param_arn = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter"
}

# svc 역할(devine-s3-role)은 CloudFormation 소유라 역할은 두고 인라인 정책만 붙인다
resource "aws_iam_role_policy" "svc_params" {
  name = "devine-prod-params"
  role = "devine-s3-role"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadProdParams"
        Effect   = "Allow"
        Action   = ["ssm:GetParametersByPath", "ssm:GetParameters", "ssm:GetParameter"]
        Resource = ["${local.param_arn}/devine/prod", "${local.param_arn}/devine/prod/*"]
      },
      {
        Sid      = "WriteTlsCert"
        Effect   = "Allow"
        Action   = "ssm:PutParameter"
        Resource = "${local.param_arn}/devine/prod/tls/*"
      },
    ]
  })
}
