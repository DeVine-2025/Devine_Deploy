locals {
  log_services = ["api", "realtime", "ai", "nginx"]
  log_arn      = "arn:aws:logs:${var.region}:${data.aws_caller_identity.current.account_id}:log-group:/devine/prod"
}

# 컨테이너 표준 출력을 Docker awslogs 드라이버가 보낸다(CloudWatch 에이전트는 1GB 서버에서 메모리 82~155MB라 쓰지 않음)
resource "aws_cloudwatch_log_group" "svc" {
  #checkov:skip=CKV_AWS_158:CloudWatch Logs 기본 암호화로 저장된다. 고객 관리 KMS 키는 월 $1이 붙어 운영 비용 상한을 넘긴다
  #checkov:skip=CKV_AWS_338:장애 확인용 30일이면 충분하고, 1년 보관은 무료 한도(5GB)를 넘길 수 있다
  for_each          = toset(local.log_services)
  name              = "/devine/prod/${each.key}"
  retention_in_days = 30
}

# svc 역할(devine-s3-role)은 CloudFormation 소유라 인라인 정책만 붙인다. 그룹은 Terraform이 만들므로 그룹 생성 권한은 주지 않는다
resource "aws_iam_role_policy" "svc_logs" {
  name = "devine-prod-logs"
  role = "devine-s3-role"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "WriteContainerLogs"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = [for s in local.log_services : "${local.log_arn}/${s}:*"]
    }]
  })
}

# 무료 한도는 월 5GB(수집). 하루 150MB면 월 4.5GB 속도라 그 전에 알린다
resource "aws_cloudwatch_metric_alarm" "log_ingestion" {
  alarm_name          = "devine-prod-log-ingestion"
  alarm_description   = "CloudWatch Logs 하루 수집량이 무료 한도(월 5GB)를 넘을 속도"
  comparison_operator = "GreaterThanThreshold"
  threshold           = 150 * 1024 * 1024
  evaluation_periods  = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]

  metric_query {
    id          = "total"
    expression  = "SUM(METRICS())"
    label       = "IncomingBytes 합계"
    return_data = true
  }

  dynamic "metric_query" {
    for_each = local.log_services
    content {
      id = "m_${metric_query.value}"
      metric {
        namespace   = "AWS/Logs"
        metric_name = "IncomingBytes"
        dimensions  = { LogGroupName = "/devine/prod/${metric_query.value}" }
        period      = 86400
        stat        = "Sum"
      }
    }
  }
}
