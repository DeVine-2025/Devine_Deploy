locals {
  param_arn = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter"
}

resource "aws_iam_role_policy" "svc_params" {
  name = "devine-prod-params"
  role = aws_iam_role.svc.name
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
