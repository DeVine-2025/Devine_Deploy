# 운영 배포: GitHub Actions(Environment prod) → OIDC 역할 → SSM 문서 → svc의 deploy.sh. 입력은 서비스 이름과 커밋 SHA뿐이다
resource "aws_ssm_document" "deploy" {
  name            = "devine-prod-deploy"
  document_type   = "Command"
  document_format = "JSON"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "devine 운영 서비스 하나를 커밋 SHA 태그 이미지로 배포"
    parameters = {
      service = { type = "String", allowedValues = ["api", "realtime", "ai"] }
      tag     = { type = "String", allowedPattern = "^[0-9a-f]{40}$" }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "deploy"
      inputs = {
        timeoutSeconds = "1200"
        runCommand     = ["sudo -u ubuntu -H /usr/local/bin/devine-deploy.sh deploy {{ service }} {{ tag }}"]
      }
    }]
  })
}

resource "aws_iam_role" "deploy" {
  name = "devine-prod-deploy"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        StringLike = {
          "token.actions.githubusercontent.com:sub" = [
            "repo:DeVine-2025/DeVine_BackEnd:environment:prod",
            "repo:DeVine-2025/DeVine_AI:environment:prod",
          ]
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "deploy" {
  name = "send-deploy-command"
  role = aws_iam_role.deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "DeployDocument"
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = aws_ssm_document.deploy.arn
      },
      {
        Sid       = "OnlyProdSvc"
        Effect    = "Allow"
        Action    = "ssm:SendCommand"
        Resource  = "${local.ec2_arn}:instance/*"
        Condition = { StringEquals = { "ssm:resourceTag/Name" = "devine-prod-instance" } }
      },
      {
        Sid      = "ReadResult"
        Effect   = "Allow"
        Action   = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations", "ec2:DescribeInstances"]
        Resource = "*"
      },
    ]
  })
}

output "deploy_role_arn" {
  value = aws_iam_role.deploy.arn
}
