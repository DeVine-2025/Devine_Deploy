# ──────────────────────────────────────
# Load Balancer (flexible 10Mbps) + HTTPS
# ──────────────────────────────────────

resource "oci_load_balancer_load_balancer" "main" {
  compartment_id = var.compartment_ocid
  display_name   = "devine-dev-lb"
  shape          = "flexible"
  is_private     = false
  ip_mode        = "IPV4"
  subnet_ids     = [oci_core_subnet.public.id]

  shape_details {
    minimum_bandwidth_in_mbps = 10
    maximum_bandwidth_in_mbps = 10
  }
}

resource "oci_load_balancer_backend_set" "svc" {
  load_balancer_id = oci_load_balancer_load_balancer.main.id
  name             = "svc-backend"
  policy           = "ROUND_ROBIN"

  health_checker {
    protocol            = "HTTP"
    port                = 80
    url_path            = "/actuator/health"
    return_code         = 200
    response_body_regex = ".*"
    interval_ms         = 10000
    timeout_in_millis   = 3000
    retries             = 3
  }
}

resource "oci_load_balancer_backend" "svc" {
  load_balancer_id = oci_load_balancer_load_balancer.main.id
  backendset_name  = oci_load_balancer_backend_set.svc.name
  ip_address       = "10.1.1.125"
  port             = 80
  weight           = 1
  backup           = false
  drain            = false
  offline          = false
}

# HTTP(80) → HTTPS 리다이렉트
resource "oci_load_balancer_listener" "http" {
  load_balancer_id         = oci_load_balancer_load_balancer.main.id
  name                     = "http-listener"
  default_backend_set_name = oci_load_balancer_backend_set.svc.name
  port                     = 80
  protocol                 = "HTTP"
  rule_set_names           = [oci_load_balancer_rule_set.https_redirect.name]

  connection_configuration {
    idle_timeout_in_seconds = "60"
  }
}

# HTTPS(443)
resource "oci_load_balancer_listener" "https" {
  load_balancer_id         = oci_load_balancer_load_balancer.main.id
  name                     = "https-listener"
  default_backend_set_name = oci_load_balancer_backend_set.svc.name
  port                     = 443
  protocol                 = "HTTP"

  ssl_configuration {
    # 인증서는 certbot 갱신 때 Terraform 밖에서 등록·회전된다
    certificate_name        = "dev_devine_20261024_203615"
    cipher_suite_name       = "oci-modern-ssl-cipher-suite-v1"
    protocols               = ["TLSv1.2"]
    server_order_preference = "ENABLED"
    verify_depth            = 1
    verify_peer_certificate = false
  }

  connection_configuration {
    idle_timeout_in_seconds = "180"
  }

  lifecycle {
    # certbot 갱신 시 인증서 이름이 회전되므로 드리프트 무시.
    ignore_changes = [ssl_configuration[0].certificate_name]
  }
}

resource "oci_load_balancer_rule_set" "https_redirect" {
  load_balancer_id = oci_load_balancer_load_balancer.main.id
  name             = "https_redirect"

  items {
    action = "REDIRECT"

    conditions {
      attribute_name  = "PATH"
      attribute_value = "/"
      operator        = "FORCE_LONGEST_PREFIX_MATCH"
    }

    redirect_uri {
      protocol = "HTTPS"
      port     = 443
      query    = "{query}"
    }

    response_code = 301
  }
}
