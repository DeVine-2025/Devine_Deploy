data "oci_core_images" "ubuntu_arm" {
  compartment_id           = var.compartment_id
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "22.04"
  shape                    = "VM.Standard.A1.Flex"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

locals {
  servers = var.create_instances ? {
    svc = { ip = var.svc_private_ip, nsg = oci_core_network_security_group.svc.id }
    db  = { ip = var.db_private_ip, nsg = oci_core_network_security_group.db.id }
  } : {}

  user_data = {
    for role in ["svc", "db"] : role => join("\n", [
      templatefile("${path.module}/cloud-init/header.sh.tftpl", {
        env            = var.env
        role           = role
        domain         = var.domain
        vault_id       = oci_kms_vault.main.id
        swap_gb        = var.swap_size_gb
        db_ip          = var.db_private_ip
        deploy_key     = var.deploy_ssh_public_key
        alert_topic_id = oci_ons_notification_topic.alerts.id
      }),
      file("${path.module}/cloud-init/common.sh"),
      file("${path.module}/cloud-init/${role}.sh"),
    ])
  }
}

resource "oci_core_instance" "server" {
  for_each            = local.servers
  availability_domain = var.availability_domain
  compartment_id      = var.compartment_id
  display_name        = "${local.name}-${each.key}"
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = var.instance_ocpus
    memory_in_gbs = var.instance_memory_gbs
  }

  source_details {
    source_type             = "image"
    source_id               = data.oci_core_images.ubuntu_arm.images[0].id
    boot_volume_size_in_gbs = var.boot_volume_size_gb
    boot_volume_vpus_per_gb = "10"
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.private.id
    assign_public_ip = false
    private_ip       = each.value.ip
    hostname_label   = "${var.env}-${each.key}"
    nsg_ids          = [each.value.nsg]
  }

  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  launch_options {
    is_pv_encryption_in_transit_enabled = true
  }

  metadata = {
    ssh_authorized_keys = var.ssh_public_key
    user_data           = base64encode(local.user_data[each.key])
  }

  freeform_tags = {
    project = "devine"
    env     = var.env
    role    = each.key
  }

  lifecycle {
    ignore_changes = [
      defined_tags,
      # 스크립트 변경은 -replace로 명시적으로 반영한다(02-0 Terraform 표)
      metadata["user_data"],
      source_details[0].source_id,
    ]
  }
}

resource "oci_core_volume" "db_data" {
  count               = var.create_instances ? 1 : 0
  compartment_id      = var.compartment_id
  availability_domain = var.availability_domain
  display_name        = "${local.name}-db-data"
  size_in_gbs         = var.db_data_volume_size_gb

  freeform_tags = {
    project = "devine"
    env     = var.env
    role    = "db"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "oci_core_volume_attachment" "db_data" {
  count           = var.create_instances ? 1 : 0
  attachment_type = "paravirtualized"
  instance_id     = oci_core_instance.server["db"].id
  volume_id       = oci_core_volume.db_data[0].id
  display_name    = "${local.name}-db-data"
}
