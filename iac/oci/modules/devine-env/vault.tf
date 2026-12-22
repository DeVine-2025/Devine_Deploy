# secret 값은 Terraform 밖에서 사람이 넣는다(state에 평문을 남기지 않기 위해). 여기서는 Vault와 키만 만든다
resource "oci_kms_vault" "main" {
  compartment_id = var.compartment_id
  display_name   = "${local.name}-vault"
  vault_type     = "DEFAULT"
}

resource "oci_kms_key" "secrets" {
  compartment_id      = var.compartment_id
  display_name        = "${local.name}-secrets-key"
  management_endpoint = oci_kms_vault.main.management_endpoint
  protection_mode     = "SOFTWARE"
  key_shape {
    algorithm = "AES"
    length    = 32
  }
}
