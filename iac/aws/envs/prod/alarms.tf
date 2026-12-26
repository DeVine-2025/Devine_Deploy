locals {
  metric_ns = "Devine/Prod"
  host_dim  = { Host = "svc" }
}

# devine-metrics.sh(cron 5분)가 이 네임스페이스로만 보낸다
resource "aws_iam_role_policy" "svc_metrics" {
  name = "devine-prod-metrics"
  role = aws_iam_role.svc.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PutServerMetrics"
      Effect    = "Allow"
      Action    = "cloudwatch:PutMetricData"
      Resource  = "*"
      Condition = { StringEquals = { "cloudwatch:namespace" = local.metric_ns } }
    }]
  })
}

# 메모리 지표는 생존 신호를 겸한다: 3주기(15분) 안 들어오면 스크립트·cron·권한 고장으로 보고 울린다
resource "aws_cloudwatch_metric_alarm" "svc_memory" {
  alarm_name          = "devine-prod-svc-memory"
  alarm_description   = "svc 사용 가능 메모리 50MB 미만 15분, 또는 지표 미수신 15분(devine-metrics.sh·cron 확인)"
  namespace           = local.metric_ns
  metric_name         = "MemAvailableMB"
  dimensions          = local.host_dim
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 3
  threshold           = 50
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "svc_disk" {
  alarm_name          = "devine-prod-svc-disk"
  alarm_description   = "svc 루트 디스크 80% 초과"
  namespace           = local.metric_ns
  metric_name         = "DiskUsedPercent"
  dimensions          = local.host_dim
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# 배포 중 starting은 정상으로 센다. 10분 연속 unhealthy·멈춤·없음이면 울린다
resource "aws_cloudwatch_metric_alarm" "svc_containers" {
  alarm_name          = "devine-prod-svc-containers"
  alarm_description   = "svc 컨테이너(nginx·api·realtime·ai)가 10분 넘게 unhealthy·멈춤·없음"
  namespace           = local.metric_ns
  metric_name         = "UnhealthyContainers"
  dimensions          = local.host_dim
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# unlimited 모드에서 갚지 못한 초과 크레딧이 쌓이면 요금이 된다(03-0 7절 CPU 크레딧)
resource "aws_cloudwatch_metric_alarm" "cpu_surplus" {
  for_each = {
    svc = data.aws_instance.svc.id
    db  = data.aws_instance.db.id
  }

  alarm_name          = "devine-prod-${each.key}-cpu-surplus-credit"
  alarm_description   = "${each.key} CPU 초과 크레딧 잔액이 생김(갚지 못하면 요금)"
  namespace           = "AWS/EC2"
  metric_name         = "CPUSurplusCreditBalance"
  dimensions          = { InstanceId = each.value }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

# 로그 지표 필터. 앱 쪽 고정 문구는 BackEnd #457에서 넣는다
locals {
  log_metrics = {
    nginx_5xx = {
      group   = "nginx"
      pattern = "[ip, dash, user, time, request, status = 5*, ...]"
      metric  = "Http5xx"
      alarm   = { threshold = 5, desc = "nginx 5xx 응답이 5분에 5건 이상" }
    }
    payment_fail = {
      group   = "api"
      pattern = "?PAYMENT_FAIL ?WEBHOOK_FAIL"
      metric  = "PaymentFailures"
      alarm   = { threshold = 1, desc = "결제·웹훅 처리 실패 로그(PAYMENT_FAIL·WEBHOOK_FAIL)" }
    }
    report_stalled = {
      group   = "api"
      pattern = "REPORT_STALLED"
      metric  = "ReportStalled"
      alarm   = { threshold = 1, desc = "정체된 리포트를 복구 스케줄러가 정리함(REPORT_STALLED)" }
    }
    hikari_api = {
      group   = "api"
      pattern = "HIKARI_PENDING"
      metric  = "HikariPending"
      alarm   = { threshold = 3, desc = "DB 커넥션 대기가 5분 중 3분 이상(HIKARI_PENDING, api·realtime 합계)" }
    }
    hikari_realtime = {
      group   = "realtime"
      pattern = "HIKARI_PENDING"
      metric  = "HikariPending"
      alarm   = null
    }
  }
}

resource "aws_cloudwatch_log_metric_filter" "app" {
  for_each       = local.log_metrics
  name           = "devine-prod-${replace(each.key, "_", "-")}"
  log_group_name = aws_cloudwatch_log_group.svc[each.value.group].name
  pattern        = each.value.pattern

  metric_transformation {
    namespace = local.metric_ns
    name      = each.value.metric
    value     = "1"
  }
}

resource "aws_cloudwatch_metric_alarm" "app" {
  for_each            = { for k, v in local.log_metrics : k => v if v.alarm != null }
  alarm_name          = "devine-prod-${replace(each.key, "_", "-")}"
  alarm_description   = each.value.alarm.desc
  namespace           = local.metric_ns
  metric_name         = each.value.metric
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = each.value.alarm.threshold
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}
