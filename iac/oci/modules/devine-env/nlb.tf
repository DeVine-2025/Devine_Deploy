resource "oci_network_load_balancer_network_load_balancer" "main" {
  compartment_id             = var.compartment_id
  display_name               = "${local.name}-nlb"
  subnet_id                  = oci_core_subnet.public.id
  network_security_group_ids = [oci_core_network_security_group.nlb.id]
  is_private                 = false
}

# 인증서 최초 발급(certbot standalone) 중에도 정상으로 보이도록 HTTP 경로가 아니라 TCP로 확인한다
resource "oci_network_load_balancer_backend_set" "web" {
  for_each                 = toset([for p in local.web_ports : tostring(p)])
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  name                     = "web-${each.value}"
  policy                   = "FIVE_TUPLE"
  is_preserve_source       = true

  health_checker {
    protocol           = "TCP"
    port               = tonumber(each.value)
    interval_in_millis = 10000
    timeout_in_millis  = 3000
    retries            = 3
  }
}

resource "oci_network_load_balancer_backend" "svc" {
  for_each                 = oci_network_load_balancer_backend_set.web
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  backend_set_name         = each.value.name
  ip_address               = var.svc_private_ip
  port                     = tonumber(each.key)
}

resource "oci_network_load_balancer_listener" "web" {
  for_each                 = oci_network_load_balancer_backend_set.web
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  name                     = "tcp-${each.key}"
  default_backend_set_name = each.value.name
  port                     = tonumber(each.key)
  protocol                 = "TCP"
}
