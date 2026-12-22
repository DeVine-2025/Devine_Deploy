# 사람용. CI용은 ci.tf
resource "oci_bastion_bastion" "ops" {
  compartment_id               = var.compartment_id
  bastion_type                 = "STANDARD"
  name                         = "devine${var.env}ops"
  target_subnet_id             = oci_core_subnet.private.id
  client_cidr_block_allow_list = var.bastion_client_cidrs
  max_session_ttl_in_seconds   = 10800
}
