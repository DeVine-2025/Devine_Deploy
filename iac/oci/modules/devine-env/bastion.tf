# 사람용. CI용은 ci.tf
resource "oci_bastion_bastion" "ops" {
  compartment_id               = var.compartment_id
  bastion_type                 = "STANDARD"
  name                         = "devine${var.env}ops"
  target_subnet_id             = oci_core_subnet.private.id
  client_cidr_block_allow_list = var.bastion_client_cidrs
  max_session_ttl_in_seconds   = 10800
}

# 팀원 서버 접속. 조회·네트워크 권한은 그룹의 테넌시 정책에 이미 있다. use bastion에 조건을 걸면 세션 생성이 거부된다(ci.tf)
resource "oci_identity_policy" "developers_bastion" {
  count          = var.developer_group == "" ? 0 : 1
  compartment_id = var.compartment_id
  name           = "${local.name}-developers-bastion"
  description    = "${local.name} 팀원: 사람용 Bastion 세션"
  statements = [
    "Allow group ${var.developer_group} to use bastion in compartment id ${var.compartment_id}",
    "Allow group ${var.developer_group} to manage bastion-session in compartment id ${var.compartment_id} where target.bastion.ocid = '${oci_bastion_bastion.ops.id}'",
  ]
}
