variable "tenancy_ocid" { type = string }
variable "user_ocid" { type = string }
variable "fingerprint" { type = string }
variable "private_key_path" { type = string }
variable "region" {
  type    = string
  default = "ap-chuncheon-1"
}
variable "availability_domain" {
  type    = string
  default = "DGVa:AP-CHUNCHEON-1-AD-1"
}
variable "ssh_public_key" { type = string }
variable "deploy_ssh_public_key" { type = string }
variable "ci_api_public_key" { type = string }
variable "create_instances" {
  type    = bool
  default = false
}
variable "alert_email" {
  type    = string
  default = ""
}
