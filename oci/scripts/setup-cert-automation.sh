#!/bin/bash
# ──────────────────────────────────────
# dev.devine.kr 인증서 자동 갱신 설치 (svc 인스턴스에서 1회 실행, root 권한)
#
#   certbot.timer (하루 2회)
#     → certbot renew          : 만료 30일 전 dns-route53 플러그인으로 자동 재발급
#     → deploy hook            : OCI LB에 새 인증서 등록 + 리스너 전환
#
# 선행 조건
#   1) oci/iam-cert-automation.tf 를 apply 해서 instance principal 부여
#   2) Route53 전용 IAM 유저 액세스 키 (oci/scripts/route53-certbot-policy.json 정책)
#
# 사용법:
#   sudo AWS_ACCESS_KEY_ID=AKIA... AWS_SECRET_ACCESS_KEY=... ./setup-cert-automation.sh
# ──────────────────────────────────────
set -euo pipefail

DOMAIN="dev.devine.kr"
HOOK_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lb-cert-deploy.sh"
HOOK_DST="/etc/letsencrypt/renewal-hooks/deploy/10-oci-lb.sh"
RENEWAL_CONF="/etc/letsencrypt/renewal/${DOMAIN}.conf"

[[ $EUID -eq 0 ]] || { echo "root로 실행하세요 (sudo)"; exit 1; }
: "${AWS_ACCESS_KEY_ID:?AWS_ACCESS_KEY_ID 환경변수 필요}"
: "${AWS_SECRET_ACCESS_KEY:?AWS_SECRET_ACCESS_KEY 환경변수 필요}"

echo "── 1/6 패키지 설치 ──"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y jq curl certbot python3-certbot-dns-route53

echo "── 2/6 OCI CLI 설치 ──"
if [[ ! -x /usr/local/bin/oci ]]; then
  curl -fsSL https://raw.githubusercontent.com/oracle/oci-cli/master/scripts/install/install.sh \
    -o /tmp/oci-install.sh
  bash /tmp/oci-install.sh --accept-all-defaults \
    --install-dir /usr/local/lib/oracle-cli \
    --exec-dir /usr/local/bin
  rm -f /tmp/oci-install.sh
fi
/usr/local/bin/oci --version

echo "── 3/6 instance principal 동작 확인 ──"
COMPARTMENT_ID=$(curl -sf -H "Authorization: Bearer Oracle" \
  http://169.254.169.254/opc/v2/instance/ | jq -r '.compartmentId')
/usr/local/bin/oci --auth instance_principal lb load-balancer list \
  --compartment-id "$COMPARTMENT_ID" --display-name devine-dev-lb \
  --query 'data[0]."display-name"' --raw-output
echo "  → LB 조회 성공 (권한 정상)"

echo "── 4/6 Route53 자격증명 배치 ──"
install -d -m 700 /root/.aws
cat > /root/.aws/config <<EOF
[default]
region = ap-northeast-2
EOF
cat > /root/.aws/credentials <<EOF
[default]
aws_access_key_id = ${AWS_ACCESS_KEY_ID}
aws_secret_access_key = ${AWS_SECRET_ACCESS_KEY}
EOF
chmod 600 /root/.aws/credentials /root/.aws/config

echo "── 5/6 갱신 방식을 manual → dns-route53 으로 전환 ──"
# --manual 로 발급된 인증서는 certbot renew 가 자동 갱신을 거부하므로
# renewal 설정의 authenticator 를 바꿔준다. (재발급 불필요 = rate limit 소모 없음)
if [[ -f "$RENEWAL_CONF" ]]; then
  cp -a "$RENEWAL_CONF" "${RENEWAL_CONF}.bak.$(date -u +%Y%m%d%H%M%S)"
  sed -i \
    -e 's/^authenticator *=.*/authenticator = dns-route53/' \
    -e '/^manual_public_ip_logging_ok/d' \
    -e '/^pref_challs/d' \
    "$RENEWAL_CONF"
  grep -q '^authenticator = dns-route53' "$RENEWAL_CONF" \
    || { echo "ERROR: authenticator 치환 실패, ${RENEWAL_CONF} 확인 필요"; exit 1; }
  echo "  → $(grep '^authenticator' "$RENEWAL_CONF")"
else
  echo "ERROR: $RENEWAL_CONF 없음. 먼저 인증서를 발급하세요."
  exit 1
fi

echo "── 6/6 deploy hook 설치 ──"
install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
install -m 750 "$HOOK_SRC" "$HOOK_DST"
touch /var/log/lb-cert-deploy.log && chmod 640 /var/log/lb-cert-deploy.log

systemctl enable --now certbot.timer
systemctl list-timers certbot.timer --no-pager || true

cat <<'DONE'

────────────────────────────────────────
설치 완료. 다음 순서로 검증하세요.

1) 갱신 경로 점검 (실제 발급 없이 DNS 챌린지까지 검증)
     sudo certbot renew --dry-run

2) deploy hook 단독 실행 → 현재 인증서를 LB에 실제 반영
     sudo RENEWED_LINEAGE=/etc/letsencrypt/live/dev.devine.kr /etc/letsencrypt/renewal-hooks/deploy/10-oci-lb.sh
     sudo tail -30 /var/log/lb-cert-deploy.log

3) 서빙 인증서 확인
     echo | openssl s_client -connect dev.devine.kr:443 -servername dev.devine.kr 2>/dev/null \
       | openssl x509 -noout -dates
────────────────────────────────────────
DONE
