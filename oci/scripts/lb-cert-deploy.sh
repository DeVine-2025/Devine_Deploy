#!/bin/bash
# ──────────────────────────────────────
# certbot deploy-hook: 갱신된 인증서를 OCI LB에 반영
#
# 배치 위치: /etc/letsencrypt/renewal-hooks/deploy/10-oci-lb.sh
# 실행 주체: root (certbot.timer → certbot renew → deploy hook)
# 인증 방식: instance principal (iam-cert-automation.tf 참조)
#
# OCI LB 인증서는 내용 수정이 불가능하므로 매번 새 이름으로 등록한 뒤
# 리스너를 새 인증서로 전환한다.
#
# UpdateListener는 생략한 필드가 기본값으로 초기화될 수 있다(문서상 불명확).
# 따라서 현재 리스너 설정을 전부 읽어 인증서 이름만 바꿔 그대로 되돌려준다.
# ──────────────────────────────────────
set -euo pipefail

DOMAIN="dev.devine.kr"
LB_DISPLAY_NAME="devine-dev-lb"
LISTENER_NAME="https-listener"
CERT_PREFIX="devine-kr-cert-"   # 이 접두사를 가진 인증서만 정리 대상
KEEP_OLD=1                      # 새 인증서 외에 남겨둘 과거 인증서 개수
OCI_BIN="/usr/local/bin/oci"
LOG="/var/log/lb-cert-deploy.log"

exec >>"$LOG" 2>&1
echo "=== $(date -Is) deploy hook 시작 ==="

# certbot이 다른 도메인을 갱신했을 때는 건너뛴다
if [[ "${RENEWED_LINEAGE:-}" != "/etc/letsencrypt/live/${DOMAIN}" ]]; then
  echo "대상 아님, 건너뜀 (RENEWED_LINEAGE=${RENEWED_LINEAGE:-unset})"
  exit 0
fi

FULLCHAIN="${RENEWED_LINEAGE}/fullchain.pem"
PRIVKEY="${RENEWED_LINEAGE}/privkey.pem"

# ── 공개키 일치 검증 (RSA/ECDSA 모두 동작) ──
if [[ "$(openssl x509 -noout -pubkey -in "$FULLCHAIN" | openssl md5)" \
   != "$(openssl pkey -pubout -in "$PRIVKEY" | openssl md5)" ]]; then
  echo "ERROR: 인증서와 개인키가 일치하지 않음"
  exit 1
fi
echo "키 매칭 확인 완료"

oci_cli() { "$OCI_BIN" --auth instance_principal "$@"; }

# OCI CLI는 JSON 출력 키를 kebab-case로 내보낸다. 버전에 따른 차이를 없애기 위해
# camelCase로 정규화한 뒤 참조한다.
# 주의: listeners는 "https-listener"처럼 이름 자체가 맵 키이므로,
#       대상을 먼저 꺼낸 뒤에 정규화해야 키가 훼손되지 않는다.
CAMELIZE='
  def camelize:
    walk(
      if type == "object" then
        with_entries(.key |= (split("-") | .[0] + (.[1:] | map((.[0:1]|ascii_upcase) + .[1:]) | join(""))))
      else . end
    );'

# ── 컴파트먼트/LB 식별 (OCID 하드코딩 없이 인스턴스 메타데이터에서 조회) ──
COMPARTMENT_ID=$(curl -sf -H "Authorization: Bearer Oracle" \
  http://169.254.169.254/opc/v2/instance/ | jq -r '.compartmentId')
LB_ID=$(oci_cli lb load-balancer list \
  --compartment-id "$COMPARTMENT_ID" \
  --display-name "$LB_DISPLAY_NAME" \
  --query 'data[0].id' --raw-output)
echo "LB: $LB_ID"

# ── 현재 리스너 설정 스냅샷 ──
L=$(oci_cli lb load-balancer get --load-balancer-id "$LB_ID" \
    | jq -c --arg ln "$LISTENER_NAME" "$CAMELIZE"' .data.listeners[$ln] | camelize')
if [[ -z "$L" || "$L" == "null" ]]; then
  echo "ERROR: 리스너 '$LISTENER_NAME' 를 찾지 못함"
  exit 1
fi
jqL() { echo "$L" | jq -r "$1"; }

BACKEND_SET=$(jqL '.defaultBackendSetName')
PORT=$(jqL '.port')
PROTOCOL=$(jqL '.protocol')
echo "현재 리스너: port=$PORT protocol=$PROTOCOL backendSet=$BACKEND_SET cert=$(jqL '.sslConfiguration.certificateName')"

# ── 새 인증서 등록 ──
NEW_CERT_NAME="${CERT_PREFIX}$(date -u +%Y%m%d%H%M%S)"
echo "인증서 등록: $NEW_CERT_NAME"
oci_cli lb certificate create \
  --load-balancer-id "$LB_ID" \
  --certificate-name "$NEW_CERT_NAME" \
  --public-certificate-file "$FULLCHAIN" \
  --private-key-file "$PRIVKEY" \
  --wait-for-state SUCCEEDED >/dev/null

# ── 리스너 전환 (기존 설정 전량 재지정 + 인증서 이름만 교체) ──
args=(
  --load-balancer-id "$LB_ID"
  --listener-name "$LISTENER_NAME"
  --default-backend-set-name "$BACKEND_SET"
  --port "$PORT"
  --protocol "$PROTOCOL"
  --ssl-certificate-name "$NEW_CERT_NAME"
)
add_if_set() {  # add_if_set <플래그> <jq 경로>
  local v; v=$(jqL "$2")
  [[ -n "$v" && "$v" != "null" ]] && args+=("$1" "$v") || true
}
add_if_set --cipher-suite-name           '.sslConfiguration.cipherSuiteName'
add_if_set --server-order-preference     '.sslConfiguration.serverOrderPreference'
add_if_set --ssl-verify-depth            '.sslConfiguration.verifyDepth'
add_if_set --ssl-verify-peer-certificate '.sslConfiguration.verifyPeerCertificate'
add_if_set --ssl-session-resumption      '.sslConfiguration.hasSessionResumption'
add_if_set --connection-configuration-idle-timeout '.connectionConfiguration.idleTimeoutInSeconds'
add_if_set --path-route-set-name         '.pathRouteSetName'
add_if_set --routing-policy-name         '.routingPolicyName'

# 복합 타입은 JSON 배열 문자열로 넘긴다. 비어 있으면 생략.
# (변수명 path는 zsh에서 PATH와 연동되는 특수 변수이므로 사용하지 않는다)
for pair in "--protocols:.sslConfiguration.protocols" \
            "--rule-set-names:.ruleSetNames" \
            "--hostname-names:.hostnameNames"; do
  flag=${pair%%:*}; jq_path=${pair#*:}
  val=$(echo "$L" | jq -c "$jq_path // []")
  [[ "$val" != "[]" ]] && args+=("$flag" "$val") || true
done

echo "리스너 갱신: ${args[*]}"
oci_cli lb listener update "${args[@]}" --force --wait-for-state SUCCEEDED >/dev/null
echo "리스너 전환 완료 → $NEW_CERT_NAME"

# ── 검증: 실제 서빙되는 인증서 만료일이 새 것과 같은지 ──
sleep 5
served=$(echo | openssl s_client -connect "${DOMAIN}:443" -servername "$DOMAIN" 2>/dev/null \
         | openssl x509 -noout -enddate | cut -d= -f2)
expected=$(openssl x509 -noout -enddate -in "$FULLCHAIN" | cut -d= -f2)
if [[ "$served" == "$expected" ]]; then
  echo "검증 성공: notAfter=$served"
else
  echo "WARNING: 서빙 인증서 불일치 (서빙=$served / 기대=$expected)"
fi

# ── 과거 인증서 정리 ──
# 접두사가 일치하는 것만 대상. 사용 중인 인증서는 OCI가 삭제를 거부하므로 안전하다.
# 수동 생성분(devine-kr-cert, dev.devine-kr-0527-2 등)은 접두사가 달라 건드리지 않는다.
mapfile -t old_certs < <(
  oci_cli lb certificate list --load-balancer-id "$LB_ID" \
    | jq -r "$CAMELIZE"' .data[] | camelize | .certificateName' \
    | grep "^${CERT_PREFIX}" | grep -v "^${NEW_CERT_NAME}$" \
    | sort -r | tail -n +$((KEEP_OLD + 1)) || true
)
for c in ${old_certs[@]+"${old_certs[@]}"}; do
  echo "구 인증서 삭제 시도: $c"
  if oci_cli lb certificate delete --load-balancer-id "$LB_ID" \
       --certificate-name "$c" --force >/dev/null 2>&1; then
    echo "  삭제됨"
  else
    echo "  건너뜀 (사용 중이거나 삭제 불가)"
  fi
done

echo "=== $(date -Is) deploy hook 완료 ==="
