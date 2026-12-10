#!/bin/bash
# ──────────────────────────────────────
# dev.devine.kr 인증서 자동 갱신 구성 (QA svc 인스턴스에서 1회 실행)
#
# TLS는 OCI LB가 종료하므로 인증서를 LB에 올려야 한다. 구성 후 동작:
#   certbot.timer (하루 2회)
#     → certbot renew       만료 30일 전, DNS-01(Route53) 챌린지로 재발급
#     → deploy hook         oci-lb-sync.sh: LB에 새 이름으로 인증서 등록 + https-listener 전환
#
# 선행 조건
#   1) iac/oci/iam-cert-automation.tf apply → svc 인스턴스에 instance principal(LB use 권한)
#   2) devine-s3-only 유저에 DevineCertbotRoute53Policy 부착 (iac/aws/cloudformation/iam.yaml)
#
# 사용법:
#   sudo LB_OCID=ocid1.loadbalancer... ./setup-cert-automation.sh
#     /root/.aws/credentials 가 없으면 AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY 도 넘긴다.
# ──────────────────────────────────────
set -euo pipefail

DOMAIN="dev.devine.kr"
EMAIL="admin@devine.kr"
HOOK_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/oci-lb-sync.sh"
HOOK_DST="/etc/letsencrypt/renewal-hooks/deploy/oci-lb-sync.sh"
RENEWAL_CONF="/etc/letsencrypt/renewal/${DOMAIN}.conf"
OCI_BIN="/home/ubuntu/bin/oci"

[[ $EUID -eq 0 ]] || { echo "root로 실행하세요 (sudo)"; exit 1; }
[[ -n "${LB_OCID:-}" ]] || { echo "LB_OCID 가 필요합니다 (terraform output 또는 OCI 콘솔)"; exit 1; }

echo "── 1/5 패키지 설치 ──"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y certbot python3-certbot-dns-route53

echo "── 2/5 OCI CLI 설치 (ubuntu 사용자 기본 경로: ~/lib/oracle-cli, ~/bin/oci) ──"
if [[ ! -x "$OCI_BIN" ]]; then
  curl -fsSL https://raw.githubusercontent.com/oracle/oci-cli/master/scripts/install/install.sh \
    -o /tmp/oci-install.sh
  sudo -u ubuntu bash /tmp/oci-install.sh --accept-all-defaults
  rm -f /tmp/oci-install.sh
fi
"$OCI_BIN" --auth instance_principal lb load-balancer get --load-balancer-id "$LB_OCID" \
  --query 'data."display-name"' --raw-output
echo "  → LB 조회 성공 (instance principal 정상)"

echo "── 3/5 Route53 자격증명 확인 ──"
# devine-s3-only 유저 키. 이미 있으면 덮어쓰지 않는다
install -d -m 700 /root/.aws
if [[ ! -s /root/.aws/credentials ]]; then
  [[ -n "${AWS_ACCESS_KEY_ID:-}" && -n "${AWS_SECRET_ACCESS_KEY:-}" ]] \
    || { echo "자격증명 파일이 없으면 AWS 키 환경변수 두 개를 넘겨야 합니다"; exit 1; }
  # 키는 certbot dns-route53이 쓰는 root 자격증명 파일에 저장한다
  HOME=/root aws configure set region ap-northeast-2
  HOME=/root aws configure set aws_access_key_id "$AWS_ACCESS_KEY_ID"
  HOME=/root aws configure set aws_secret_access_key "$AWS_SECRET_ACCESS_KEY"
fi

echo "── 4/5 deploy hook 설치 ──"
install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
sed "s|__LB_OCID__|${LB_OCID}|" "$HOOK_SRC" > "$HOOK_DST"
chmod 700 "$HOOK_DST"

echo "── 5/5 인증서 발급 또는 갱신 방식 전환 ──"
if [[ -f "$RENEWAL_CONF" ]]; then
  # --manual 로 발급된 인증서는 자동 갱신이 안 되므로 authenticator만 바꾼다 (재발급 없음)
  cp -a "$RENEWAL_CONF" "${RENEWAL_CONF}.bak"
  sed -i 's/^authenticator *=.*/authenticator = dns-route53/' "$RENEWAL_CONF"
else
  certbot certonly --dns-route53 --non-interactive --agree-tos -m "$EMAIL" -d "$DOMAIN"
  # 최초 발급은 deploy hook이 돌지 않으므로 직접 실행
  RENEWED_LINEAGE="/etc/letsencrypt/live/${DOMAIN}" "$HOOK_DST"
fi

systemctl enable --now certbot.timer

cat <<'DONE'

설치 완료. 확인:
  sudo certbot renew --dry-run      # DNS 챌린지까지 검증 (staging, LB는 건드리지 않음)
  systemctl list-timers certbot.timer
  echo | openssl s_client -connect dev.devine.kr:443 -servername dev.devine.kr 2>/dev/null | openssl x509 -noout -dates
DONE
