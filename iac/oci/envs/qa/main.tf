terraform {
  required_version = ">= 1.12"

  # 버킷·이름공간·인증은 backend.hcl(커밋 안 함)로 넘긴다: terraform init -backend-config=backend.hcl
  backend "oci" {
    key = "qa/terraform.tfstate"
  }

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 6.37"
    }
  }
}

provider "oci" {
  tenancy_ocid     = var.tenancy_ocid
  user_ocid        = var.user_ocid
  fingerprint      = var.fingerprint
  private_key_path = var.private_key_path
  region           = var.region
}

resource "oci_identity_compartment" "env" {
  compartment_id = var.tenancy_ocid
  name           = "devine-qa"
  description    = "DeVine QA"
  enable_delete  = true
}

module "env" {
  source = "../../modules/devine-env"

  env                   = "qa"
  tenancy_ocid          = var.tenancy_ocid
  compartment_id        = oci_identity_compartment.env.id
  region                = var.region
  availability_domain   = var.availability_domain
  domain                = "dev.devine.kr"
  ssh_public_key        = var.ssh_public_key
  deploy_ssh_public_key = var.deploy_ssh_public_key
  ci_api_public_key     = var.ci_api_public_key
  create_instances      = var.create_instances
  alert_email           = var.alert_email
  developer_group       = "devine-developers"
}

output "env" { value = module.env }
