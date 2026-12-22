resource "oci_identity_dynamic_group" "servers" {
  compartment_id = var.tenancy_ocid
  name           = "${local.name}-servers"
  description    = "${local.name} svc·db 인스턴스"
  matching_rule  = "ALL {instance.compartment.id = '${var.compartment_id}'}"
}

locals {
  dg = "'Default'/'${oci_identity_dynamic_group.servers.name}'"
}

resource "oci_identity_policy" "servers" {
  compartment_id = var.compartment_id
  name           = "${local.name}-servers"
  description    = "${local.name} 서버: 자기 환경 secret 읽기, 백업 버킷 쓰기, 로그·지표 전송"
  statements = [
    "Allow dynamic-group ${local.dg} to read secret-family in compartment id ${var.compartment_id}",
    "Allow dynamic-group ${local.dg} to read buckets in compartment id ${var.compartment_id}",
    "Allow dynamic-group ${local.dg} to manage objects in compartment id ${var.compartment_id} where target.bucket.name = '${local.name}-backup'",
    "Allow dynamic-group ${local.dg} to use log-content in compartment id ${var.compartment_id}",
    "Allow dynamic-group ${local.dg} to use metrics in compartment id ${var.compartment_id} where target.metrics.namespace = 'devine_custom'",
    "Allow dynamic-group ${local.dg} to use ons-topics in compartment id ${var.compartment_id}",
  ]
}

# 수명 주기 규칙(오래된 백업 삭제)을 Object Storage 서비스가 실행하려면 필요하다
resource "oci_identity_policy" "objectstorage_service" {
  compartment_id = var.compartment_id
  name           = "${local.name}-objectstorage-lifecycle"
  description    = "Object Storage 수명 주기 규칙 실행"
  statements = [
    "Allow service objectstorage-${var.region} to manage object-family in compartment id ${var.compartment_id}",
  ]
}
