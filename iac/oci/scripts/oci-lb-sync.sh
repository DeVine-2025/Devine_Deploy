#!/bin/bash
set -euo pipefail

export PATH="/home/ubuntu/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

LB_OCID="__LB_OCID__"
REGION="ap-chuncheon-1"
LINEAGE="/etc/letsencrypt/live/dev.devine.kr"
LISTENER="https-listener"

# 해당 인증서의 갱신이 아니면 종료
[ "${RENEWED_LINEAGE:-}" = "$LINEAGE" ] || exit 0

OCI="$(command -v oci)"

# 현재 Listener 설정이 예상과 다른 경우 작업 중단
"$OCI" lb load-balancer get \
  --auth instance_principal \
  --region "$REGION" \
  --load-balancer-id "$LB_OCID" \
  --query 'data.listeners."https-listener"' \
  | python3 -c '
import json, sys
d = json.load(sys.stdin)
s = d["ssl-configuration"]
assert d["port"] == 443
assert d["protocol"] == "HTTP"
assert d["default-backend-set-name"] == "svc-backend"
assert d["rule-set-names"] == []
assert not d["hostname-names"]
assert not d["routing-policy-name"]
assert not d["path-route-set-name"]
assert d["connection-configuration"]["idle-timeout"] == 180
assert s["protocols"] == ["TLSv1.2"]
assert s["cipher-suite-name"] == "oci-modern-ssl-cipher-suite-v1"
assert s["server-order-preference"] == "ENABLED"
assert s["has-session-resumption"] is False
assert s["verify-depth"] == 1
assert s["verify-peer-certificate"] is False
assert not s["certificate-ids"]
assert not s["trusted-certificate-authority-ids"]
'

CERT_NAME="dev_devine_$(date -u +%Y%m%d_%H%M%S)"

echo "Creating OCI certificate: $CERT_NAME"

"$OCI" lb certificate create \
  --auth instance_principal \
  --region "$REGION" \
  --load-balancer-id "$LB_OCID" \
  --certificate-name "$CERT_NAME" \
  --public-certificate-file "$LINEAGE/fullchain.pem" \
  --private-key-file "$LINEAGE/privkey.pem" \
  --wait-for-state SUCCEEDED

echo "Updating HTTPS listener"

"$OCI" lb listener update \
  --auth instance_principal \
  --region "$REGION" \
  --load-balancer-id "$LB_OCID" \
  --listener-name "$LISTENER" \
  --default-backend-set-name svc-backend \
  --port 443 \
  --protocol HTTP \
  --ssl-certificate-name "$CERT_NAME" \
  --cipher-suite-name oci-modern-ssl-cipher-suite-v1 \
  --protocols '["TLSv1.2"]' \
  --server-order-preference ENABLED \
  --ssl-session-resumption false \
  --ssl-verify-depth 1 \
  --ssl-verify-peer-certificate false \
  --connection-configuration-idle-timeout 180 \
  --rule-set-names '[]' \
  --hostname-names '[]' \
  --wait-for-state SUCCEEDED \
  --force

echo "OCI certificate updated successfully: $CERT_NAME"
logger -t oci-lb-cert "Updated HTTPS listener to $CERT_NAME"
