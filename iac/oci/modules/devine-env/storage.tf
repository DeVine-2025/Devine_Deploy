data "oci_objectstorage_namespace" "ns" {
  compartment_id = var.tenancy_ocid
}

resource "oci_objectstorage_bucket" "backup" {
  #checkov:skip=CKV_OCI_9:Oracle 관리 키로 저장 시 암호화된다. CMK는 키 회전·서비스 권한 관리가 더 필요해 미룬다
  #checkov:skip=CKV_OCI_8:수명 주기 규칙으로 8일 지난 덤프를 지운다. 버전 관리를 켜면 지운 덤프가 이전 버전으로 남아 무료 용량을 쓴다
  #checkov:skip=CKV_OCI_7:객체 이벤트를 받는 곳이 없다. 백업 실패 알림은 백업 스크립트가 보낸다
  compartment_id = var.compartment_id
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = "${local.name}-backup"
  access_type    = "NoPublicAccess"
  versioning     = "Disabled"
}

resource "oci_objectstorage_object_lifecycle_policy" "backup" {
  namespace  = data.oci_objectstorage_namespace.ns.namespace
  bucket     = oci_objectstorage_bucket.backup.name
  depends_on = [oci_identity_policy.objectstorage_service]

  rules {
    name        = "delete-old-backups"
    action      = "DELETE"
    is_enabled  = true
    target      = "objects"
    time_amount = var.backup_retention_days
    time_unit   = "DAYS"
  }
}
