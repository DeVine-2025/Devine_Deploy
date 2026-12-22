resource "aws_sns_topic" "alerts" {
  #checkov:skip=CKV_AWS_26:알람·상태 메시지뿐이라 비밀값이 없다. AWS 관리 키(aws/sns)로 암호화하면 CloudWatch 알람이 발행하지 못하고, 고객 관리 키는 월 $1이 붙는다
  name = "devine-prod-alerts"
}

resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# 시스템 장애 복구는 인스턴스 기본 자동 복구(AutoRecovery=default)가 맡고, 알람은 알림만 한다
resource "aws_cloudwatch_metric_alarm" "status" {
  for_each = {
    svc = data.aws_instance.svc.id
    db  = data.aws_instance.db.id
  }

  alarm_name          = "devine-prod-${each.key}-status-check"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed"
  dimensions          = { InstanceId = each.value }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_budgets_budget" "monthly" {
  name         = "devine-monthly"
  budget_type  = "COST"
  limit_amount = var.monthly_budget_usd
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [
      { type = "ACTUAL", pct = 80 },
      { type = "ACTUAL", pct = 100 },
      { type = "FORECASTED", pct = 100 },
    ]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value.pct
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value.type
      subscriber_email_addresses = [var.alert_email]
    }
  }
}
