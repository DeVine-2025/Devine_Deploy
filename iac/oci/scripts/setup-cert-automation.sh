#!/bin/bash
# ──────────────────────────────────────
# dev.devine.kr 인증서 자동 갱신 구성
#
# 이미 운영 중인 svc 인스턴스에서 1회 실행한다.
# 서버를 새로 만들거나 재설치하는 게 아니라, 기존 인스턴스에 아래를 추가할 뿐이다.
#   - certbot dns-route53 플러그인  : DNS-01 챌린지 자동화 (수동 TXT 등록 제거)
#   - OCI CLI                       : LB 인증서 교체 호출용
#   - deploy hook 파일 배치         : /etc/letsencrypt/renewal-hooks/deploy/
#
# 구성 후 동작:
#   certbot.timer (하루 2회)
#     → certbot renew   만료 30일 전 자동 재발급
#     → deploy hook     OCI LB에 새 인증서 등록 + 리스너 전환
#
# 선행 조건
#   1) iac/oci/iam-cert-automation.tf apply → instance principal 부여
#   2) devine-s3-only 유저에 DevineCertbotRoute53Policy 부착 (iac/aws/cloudformation/iam.yaml)
#
# 사용법:
#   sudo ./setup-cert-automation.sh
#     └ /root/.aws 에 자격증명이 이미 있으면 그대로 재사용한다.
#       없을 때만 아래처럼 키를 넘긴다:
#   sudo AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... ./setup-cert-automation.sh
# ──────────────────────────────────────
set -euo pipefail

DOMAIN="dev.devine.kr"
HOOK_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lb-cert-deploy.sh"
HOOK_DST="/etc/letsencrypt/renewal-hooks/deploy/10-oci-lb.sh"
RENEWAL_CONF="/etc/letsencrypt/renewal/${DOMAIN}.conf"

[[ $EUID -eq 0 ]] || { echo "root로 실행하세요 (sudo)"; exit 1; }

echo "── 1/6 패키지 설치 ──"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y jq curl awscli certbot python3-certbot-dns-route53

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

echo "── 4/6 Route53 자격증명 확인 ──"
# devine-s3-only 유저 키를 재사용한다 (iac/aws/cloudformation/iam.yaml의 DevineCertbotRoute53Policy).
# 이미 배치된 자격증명이 있으면 덮어쓰지 않는다 — S3 접근이 깨지면 안 되므로.
install -d -m 700 /root/.aws
if [[ -s /root/.aws/credentials ]]; then
  echo "  기존 /root/.aws/credentials 재사용 (덮어쓰지 않음)"
else
  if [[ -z "${AWS_ACCESS_KEY_ID:-}" || -z "${AWS_SECRET_ACCESS_KEY:-}" ]]; then
    echo "ERROR: /root/.aws/credentials 가 없고 AWS 키도 전달되지 않았습니다."
    echo "       devine-s3-only 키를 환경변수로 넘겨 다시 실행하세요:"
    echo "       sudo AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... $0"
    exit 1
  fi
  cat > /root/.aws/credentials <<EOF
[default]
aws_access_key_id = ${AWS_ACCESS_KEY_ID}
aws_secret_access_key = ${AWS_SECRET_ACCESS_KEY}
EOF
  echo "  자격증명 신규 배치"
fi
[[ -s /root/.aws/config ]] || printf '[default]\nregion = ap-northeast-2\n' > /root/.aws/config
chmod 600 /root/.aws/credentials /root/.aws/config

# Route53 권한이 실제로 붙어 있는지 확인 (정책 부착 누락을 여기서 잡는다)
if ! aws route53 list-hosted-zones --query 'HostedZones[0].Name' --output text >/dev/null 2>&1; then
  echo "ERROR: Route53 조회 실패. devine-s3-only 유저에 DevineCertbotRoute53Policy 가"
  echo "       부착되었는지 확인하세요 (iac/aws/cloudformation/iam.yaml 배포 필요)."
  exit 1
fi
echo "  → Route53 조회 성공 (권한 정상)"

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
