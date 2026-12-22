resource "oci_ons_notification_topic" "alerts" {
  compartment_id = var.compartment_id
  name           = "${local.name}-alerts"
  description    = "${local.name} 서버·백업 알림"
}

# 구독 확인 메일의 링크를 눌러야 알림이 간다
resource "oci_ons_subscription" "email" {
  count          = var.alert_email == "" ? 0 : 1
  compartment_id = var.compartment_id
  topic_id       = oci_ons_notification_topic.alerts.id
  protocol       = "EMAIL"
  endpoint       = var.alert_email
}

locals {
  alarms = {
    # 에이전트 지표가 끊기면 인스턴스가 멈췄거나 에이전트가 죽은 것이다
    down = {
      namespace = "oci_computeagent"
      query     = "CpuUtilization[1m].absent()"
      pending   = "PT5M"
      severity  = "CRITICAL"
      body      = "서버 지표가 5분 넘게 들어오지 않는다. 인스턴스 상태와 oracle-cloud-agent를 확인한다"
    }
    memory = {
      namespace = "oci_computeagent"
      query     = "MemoryUtilization[5m].mean() > 90"
      pending   = "PT10M"
      severity  = "WARNING"
      body      = "메모리 사용률 90% 초과가 10분 이어진다"
    }
    disk = {
      namespace = "devine_custom"
      query     = "DiskUtilization[5m].max() > 85"
      pending   = "PT5M"
      severity  = "WARNING"
      body      = "디스크 사용률 85% 초과(report-disk.sh). Docker 이미지·로그·DB 크기를 확인한다"
    }
  }
}

resource "oci_monitoring_alarm" "this" {
  for_each                     = local.alarms
  compartment_id               = var.compartment_id
  metric_compartment_id        = var.compartment_id
  display_name                 = "${local.name}-${each.key}"
  namespace                    = each.value.namespace
  query                        = each.value.query
  pending_duration             = each.value.pending
  severity                     = each.value.severity
  body                         = each.value.body
  destinations                 = [oci_ons_notification_topic.alerts.id]
  is_enabled                   = true
  message_format               = "ONS_OPTIMIZED"
  repeat_notification_duration = "PT12H"
}

# 무료 범위만 쓰므로 1센트라도 청구되면 알린다
resource "oci_budget_budget" "monthly" {
  compartment_id = var.tenancy_ocid
  display_name   = "${local.name}-monthly"
  amount         = var.budget_amount
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [var.tenancy_ocid]
}

resource "oci_budget_alert_rule" "any_spend" {
  count          = var.alert_email == "" ? 0 : 1
  budget_id      = oci_budget_budget.monthly.id
  display_name   = "any-spend"
  type           = "ACTUAL"
  threshold      = 1
  threshold_type = "PERCENTAGE"
  recipients     = var.alert_email
  message        = "${local.name} 계정에 청구가 생겼다. 비용 분석에서 서비스별 금액을 확인한다"
}
