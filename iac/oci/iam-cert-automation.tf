# ──────────────────────────────────────
# 인증서 자동 갱신용 권한
# certbot deploy-hook이 svc 인스턴스에서 instance principal로
# OCI CLI를 호출해 LB 인증서를 교체한다. (키 파일 불필요)
# ──────────────────────────────────────

resource "oci_identity_dynamic_group" "svc_cert_manager" {
  compartment_id = var.tenancy_ocid
  name           = "devine-qa-cert-renewer"
  description    = "인증서 자동 갱신: svc 인스턴스에 instance principal 부여"
  matching_rule  = "instance.id = '${oci_core_instance.svc.id}'"
}

resource "oci_identity_policy" "svc_cert_manager" {
  compartment_id = var.tenancy_ocid
  name           = "devine-qa-lb-cert-policy"
  description    = "svc 인스턴스: LB 인증서 등록/리스너 갱신만 허용 (LB 생성·삭제 불가)"

  # 'use'는 LOAD_BALANCER_INSPECT + LOAD_BALANCER_UPDATE를 포함한다.
  # LB에 인증서를 추가/삭제하고 리스너를 갱신하는 것은 모두 LB의 UPDATE에 해당하므로
  # 'manage'까지 줄 필요가 없다. LB 자체의 생성·삭제는 불가능하다.
  statements = [
    "Allow dynamic-group 'Default'/'${oci_identity_dynamic_group.svc_cert_manager.name}' to use load-balancers in tenancy",
  ]
}
