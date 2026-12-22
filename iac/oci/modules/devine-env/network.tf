locals {
  name = "devine-${var.env}"
}

resource "oci_core_vcn" "main" {
  compartment_id = var.compartment_id
  cidr_blocks    = [var.vcn_cidr]
  display_name   = "${local.name}-vcn"
  dns_label      = "devine${var.env}"
}

resource "oci_core_internet_gateway" "main" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-igw"
  enabled        = true
}

resource "oci_core_nat_gateway" "main" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-nat"
}

data "oci_core_services" "all" {
  filter {
    name   = "name"
    values = ["All .* Services In Oracle Services Network"]
    regex  = true
  }
}

resource "oci_core_service_gateway" "main" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-sgw"
  services {
    service_id = data.oci_core_services.all.services[0].id
  }
}

resource "oci_core_route_table" "public" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-public-rt"
  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.main.id
  }
}

resource "oci_core_route_table" "private" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-private-rt"
  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_nat_gateway.main.id
  }
  route_rules {
    destination       = data.oci_core_services.all.services[0].cidr_block
    destination_type  = "SERVICE_CIDR_BLOCK"
    network_entity_id = oci_core_service_gateway.main.id
  }
}

# VCN 기본 Security List는 22를 0.0.0.0/0에 연다. 서브넷에 붙이지 않고 수신 규칙은 NSG로만 둔다
resource "oci_core_security_list" "base" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-base-sl"

  egress_security_rules {
    destination = "0.0.0.0/0"
    protocol    = "all"
  }
  ingress_security_rules {
    protocol = "1"
    source   = "0.0.0.0/0"
    icmp_options {
      type = 3
      code = 4
    }
  }
}

resource "oci_core_subnet" "public" {
  compartment_id             = var.compartment_id
  vcn_id                     = oci_core_vcn.main.id
  cidr_block                 = var.public_subnet_cidr
  display_name               = "${local.name}-public"
  dns_label                  = "pub"
  route_table_id             = oci_core_route_table.public.id
  security_list_ids          = [oci_core_security_list.base.id]
  prohibit_public_ip_on_vnic = false
}

resource "oci_core_subnet" "private" {
  compartment_id             = var.compartment_id
  vcn_id                     = oci_core_vcn.main.id
  cidr_block                 = var.private_subnet_cidr
  display_name               = "${local.name}-private"
  dns_label                  = "priv"
  route_table_id             = oci_core_route_table.private.id
  security_list_ids          = [oci_core_security_list.base.id]
  prohibit_public_ip_on_vnic = true
}

resource "oci_core_network_security_group" "nlb" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-nlb-nsg"
}

resource "oci_core_network_security_group" "svc" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-svc-nsg"
}

resource "oci_core_network_security_group" "db" {
  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${local.name}-db-nsg"
}

locals {
  web_ports = [80, 443]
}

resource "oci_core_network_security_group_security_rule" "nlb_in" {
  #checkov:skip=CKV_OCI_21:stateful 규칙이 맞다. stateless로 바꾸면 응답 트래픽용 규칙을 따로 열어야 해 더 넓어진다
  for_each                  = toset([for p in local.web_ports : tostring(p)])
  network_security_group_id = oci_core_network_security_group.nlb.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = tonumber(each.value)
      max = tonumber(each.value)
    }
  }
}

resource "oci_core_network_security_group_security_rule" "nlb_out" {
  network_security_group_id = oci_core_network_security_group.nlb.id
  direction                 = "EGRESS"
  protocol                  = "6"
  destination               = var.private_subnet_cidr
  destination_type          = "CIDR_BLOCK"
}

# NLB가 클라이언트 IP를 보존하므로 svc는 인터넷 전체 출발지를 받는다(공인 IP가 없어 NLB 경유로만 닿는다)
resource "oci_core_network_security_group_security_rule" "svc_web" {
  #checkov:skip=CKV_OCI_21:stateful 규칙이 맞다. stateless로 바꾸면 응답 트래픽용 규칙을 따로 열어야 해 더 넓어진다
  for_each                  = toset([for p in local.web_ports : tostring(p)])
  network_security_group_id = oci_core_network_security_group.svc.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = tonumber(each.value)
      max = tonumber(each.value)
    }
  }
}

# Bastion 세션 끝점이 private 서브넷 안에 생긴다
resource "oci_core_network_security_group_security_rule" "ssh_from_bastion" {
  #checkov:skip=CKV_OCI_21:stateful 규칙이 맞다. stateless로 바꾸면 응답 트래픽용 규칙을 따로 열어야 해 더 넓어진다
  for_each = {
    svc = oci_core_network_security_group.svc.id
    db  = oci_core_network_security_group.db.id
  }
  network_security_group_id = each.value
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "${oci_bastion_bastion.ops.private_endpoint_ip_address}/32"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 22
      max = 22
    }
  }
}

# CI Bastion은 svc(deployer)로만 들어간다
resource "oci_core_network_security_group_security_rule" "ssh_from_ci_bastion" {
  #checkov:skip=CKV_OCI_21:stateful 규칙이 맞다. stateless로 바꾸면 응답 트래픽용 규칙을 따로 열어야 해 더 넓어진다
  network_security_group_id = oci_core_network_security_group.svc.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "${oci_bastion_bastion.ci.private_endpoint_ip_address}/32"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 22
      max = 22
    }
  }
}

resource "oci_core_network_security_group_security_rule" "db_from_svc" {
  #checkov:skip=CKV_OCI_21:stateful 규칙이 맞다. stateless로 바꾸면 응답 트래픽용 규칙을 따로 열어야 해 더 넓어진다
  for_each                  = toset(["5432", "6379"])
  network_security_group_id = oci_core_network_security_group.db.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = oci_core_network_security_group.svc.id
  source_type               = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = tonumber(each.value)
      max = tonumber(each.value)
    }
  }
}

resource "oci_core_network_security_group_security_rule" "egress_all" {
  for_each = {
    svc = oci_core_network_security_group.svc.id
    db  = oci_core_network_security_group.db.id
  }
  network_security_group_id = each.value
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
}
