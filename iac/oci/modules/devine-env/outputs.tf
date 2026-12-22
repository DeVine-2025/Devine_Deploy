output "nlb_public_ip" {
  value = [for ip in oci_network_load_balancer_network_load_balancer.main.ip_addresses : ip.ip_address if ip.is_public][0]
}
output "bastion_id" { value = oci_bastion_bastion.ops.id }
output "vault_id" { value = oci_kms_vault.main.id }
output "secrets_key_id" { value = oci_kms_key.secrets.id }
output "svc_private_ip" { value = var.svc_private_ip }
output "db_private_ip" { value = var.db_private_ip }
output "backup_bucket" { value = oci_objectstorage_bucket.backup.name }
output "namespace" { value = data.oci_objectstorage_namespace.ns.namespace }
