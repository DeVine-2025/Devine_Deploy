# CI 배포 전용. GitHub 러너 IP가 매번 바뀌어 접속 대역은 열어 두고 OCI API 키·deployer SSH 키로 막는다
resource "oci_bastion_bastion" "ci" {
  compartment_id               = var.compartment_id
  bastion_type                 = "STANDARD"
  name                         = "devine${var.env}ci"
  target_subnet_id             = oci_core_subnet.private.id
  client_cidr_block_allow_list = ["0.0.0.0/0"]
  max_session_ttl_in_seconds   = 1800
}

resource "oci_identity_user" "ci" {
  compartment_id = var.tenancy_ocid
  name           = "${local.name}-ci"
  description    = "${local.name} GitHub Actions 배포(CI Bastion 세션만)"
  # identity domain 테넌시는 이메일이 필수다. 받는 메일 서버가 없는 팀 도메인 주소를 쓴다
  email = "${local.name}-ci@devine.kr"
}

resource "oci_identity_user_capabilities_management" "ci" {
  user_id                      = oci_identity_user.ci.id
  can_use_api_keys             = true
  can_use_auth_tokens          = false
  can_use_console_password     = false
  can_use_customer_secret_keys = false
  can_use_smtp_credentials     = false
}

resource "oci_identity_api_key" "ci" {
  user_id   = oci_identity_user.ci.id
  key_value = var.ci_api_public_key
}

resource "oci_identity_group" "ci" {
  compartment_id = var.tenancy_ocid
  name           = "${local.name}-ci"
  description    = "${local.name} CI 배포"
}

resource "oci_identity_user_group_membership" "ci" {
  group_id = oci_identity_group.ci.id
  user_id  = oci_identity_user.ci.id
}

locals {
  ci_group      = "'Default'/'${oci_identity_group.ci.name}'"
  ci_bastion_if = "where target.bastion.ocid = '${oci_bastion_bastion.ci.id}'"
}

resource "oci_identity_policy" "ci" {
  compartment_id = var.compartment_id
  name           = "${local.name}-ci"
  description    = "${local.name} CI: CI Bastion 포트 포워딩 세션 생성·조회·삭제"
  # use bastion에 조건(name·ocid)을 걸면 세션 생성이 거부된다(QA 확인). 제한은 bastion-session 문장이 맡는다
  statements = [
    "Allow group ${local.ci_group} to use bastion in compartment id ${var.compartment_id}",
    "Allow group ${local.ci_group} to manage bastion-session in compartment id ${var.compartment_id} ${local.ci_bastion_if}",
    "Allow group ${local.ci_group} to read instance-family in compartment id ${var.compartment_id}",
    "Allow group ${local.ci_group} to read virtual-network-family in compartment id ${var.compartment_id}",
  ]
}
