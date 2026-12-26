#!/bin/bash
# 운영 svc 서버를 빈 Ubuntu 22.04에서 만든다(root로 실행, 실패하면 같은 명령을 다시 실행해도 된다)
#   setup-prod.sh                            : 스왑·Docker·레포·설정·인증서까지 준비만 한다(앱과 지표 전송은 켜지 않는다)
#   sudo OLD_SERVER_STOPPED=1 bash setup-prod.sh <api SHA> <realtime SHA> <ai SHA>
#                                            : 준비 + 그 커밋의 이미지로 앱과 nginx까지 띄운다. 옛 서버가 삭제·중지됐는지 콘솔에서 먼저 확인한다
#   setup-prod.sh cert                       : 옛 서버를 멈추고 고정 IP를 옮긴 뒤 한 번. certbot으로 새로 발급해 자동 갱신을 켠다(저장된 인증서가 없거나 만료됐으면 앱보다 먼저)
# 서버 조건: 역할 devine-s3-role, 운영 svc와 같은 서브넷·보안 그룹, IMDS 홉 제한 2
# 받기: curl -fsSLo /tmp/setup-prod.sh https://raw.githubusercontent.com/DeVine-2025/DeVine_Deploy/main/iac/aws/scripts/setup-prod.sh
# 서비스별 마지막 배포 SHA(서로 다를 수 있다. 30일이 지났으면 Actions cd.yml의 서비스별 deploy job에서 찾는다):
#   aws ssm list-commands --filters key=DocumentName,value=devine-prod-deploy --query 'Commands[?Status==`Success`].[RequestedDateTime,Parameters.service[0],Parameters.tag[0]]' --output text
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

DOMAIN=api.devine.kr
REGION=ap-northeast-2
REPO_URL=${REPO_URL:-https://github.com/DeVine-2025/DeVine_Deploy}
APP=/home/ubuntu/Devine_Deploy
SSL=$APP/service/nginx/ssl/live/$DOMAIN
HOOKS=/etc/letsencrypt/renewal-hooks/deploy
NO_CERT="옛 서버가 살아 있으면 거기서 RENEWED_LINEAGE=/etc/letsencrypt/live/$DOMAIN $HOOKS/devine-cert-to-ssm.sh 로 올리고, 없으면 고정 IP를 옮긴 뒤 setup-prod.sh cert를 먼저 실행한다"

die() { echo "중단: $*" >&2; exit 1; }
as_ubuntu() { sudo -u ubuntu -H "$@"; }
running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2> /dev/null)" = true ]; }

# DPkg::Lock::Timeout은 update가 쓰는 목록 잠금을 기다리지 않는다
apt_update() {
  for _ in $(seq 30); do
    apt-get -y update && return 0
    sleep 10
  done
  return 1
}

install_base() {
  # 메모리 1GB라 컨테이너보다 먼저 있어야 한다
  if ! swapon --show=NAME --noheadings | grep -qx /swapfile; then
    fallocate -l 2G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
  fi
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab

  # 첫 부팅의 자동 업데이트가 apt 잠금을 잡고 있을 수 있다
  local apt=(apt-get -o DPkg::Lock::Timeout=600 -y)
  apt_update
  "${apt[@]}" upgrade
  "${apt[@]}" install ca-certificates curl git certbot awscli python3
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    > /etc/apt/sources.list.d/docker.list
  apt_update
  "${apt[@]}" install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  usermod -aG docker ubuntu
  systemctl enable --now docker
}

fetch_cert() {
  local f
  tmp=$(mktemp -d)
  # 오류로 끝나면 RETURN이 돌지 않아 EXIT도 건다(개인키가 든 디렉터리). EXIT에서도 보이도록 tmp는 local로 두지 않는다
  trap 'rm -rf "$tmp"' RETURN EXIT
  for f in cert chain privkey; do
    aws ssm get-parameter --region "$REGION" --name "/devine/prod/tls/$DOMAIN/$f" --with-decryption \
      --query Parameter.Value --output text | sed '/^$/d' > "$tmp/$f.pem" || die "Parameter Store에서 인증서($f)를 받지 못했다. $NO_CERT"
  done
  openssl x509 -in "$tmp/cert.pem" -noout -checkend 0 > /dev/null || die "Parameter Store의 인증서가 만료됐다. $NO_CERT"
  [ "$(openssl x509 -in "$tmp/cert.pem" -noout -pubkey)" = "$(openssl pkey -in "$tmp/privkey.pem" -pubout)" ] \
    || die "Parameter Store의 인증서와 개인키가 짝이 아니다"
  cat "$tmp/cert.pem" "$tmp/chain.pem" > "$tmp/fullchain.pem"
  as_ubuntu mkdir -p "$SSL"
  install -m 644 "$tmp/fullchain.pem" "$SSL/fullchain.pem"
  install -m 600 "$tmp/privkey.pem" "$SSL/privkey.pem"
}

issue_cert() {
  [ -x "$HOOKS/devine-cert-to-ssm.sh" ] || die "먼저 인자 없이 setup-prod.sh를 실행해 준비한다"
  # standalone이 80 포트를 쓰므로 nginx를 잠시 멈춘다. 이 훅은 갱신 설정에도 저장된다
  certbot certonly --standalone --non-interactive --agree-tos -m admin@devine.kr -d "$DOMAIN" \
    --pre-hook "docker stop devine-nginx || true" --post-hook "docker start devine-nginx || true"
  # 최초 발급은 deploy 훅이 돌지 않는다
  export RENEWED_LINEAGE=/etc/letsencrypt/live/$DOMAIN
  "$HOOKS/devine-nginx-sync.sh"
  ! running devine-nginx || docker exec devine-nginx nginx -s reload
  # 올리기가 실패해도 nginx는 새 인증서를 쓰도록 마지막에 한다
  "$HOOKS/devine-cert-to-ssm.sh" || die "인증서는 발급돼 이 서버에 반영됐지만 Parameter Store에 올리지 못했다. 위 오류를 고치고 cert를 다시 실행한다"
  echo "인증서 발급 완료. 갱신 시험: certbot renew --dry-run (nginx가 잠시 멈춘다)"
}

[ "$(id -u)" = 0 ] || die "root로 실행한다"
if [ "${1:-}" = cert ] && [ $# -eq 1 ]; then issue_cert; exit 0; fi
[ $# -eq 0 ] || [ $# -eq 3 ] || die "사용: setup-prod.sh [<api SHA> <realtime SHA> <ai SHA>] | cert"
for sha in "$@"; do [[ $sha =~ ^[0-9a-f]{40}$ ]] || die "커밋 SHA 40자가 아니다: $sha"; done

# 운영 중인 서버에서 돌리면 apt가 Docker를 재시작해 서비스가 끊긴다
if command -v docker > /dev/null; then
  # 데몬만 꺼진 운영 서버에서 Docker를 켜면 앱이 함께 살아난다
  up=$(docker ps -q --filter name=^devine-) || die "Docker가 설치돼 있는데 응답하지 않는다. systemctl start docker로 켠 뒤 다시 실행한다(운영하던 서버면 앱도 함께 켜진다)"
  [ -z "$up" ] || die "이 서버에서 devine 컨테이너가 돌고 있다"
fi
if [ $# -eq 3 ]; then
  # 두 서버에서 앱이 함께 돌면 스케줄러가 마감 알림·임베딩 요청을 두 번 보낸다
  ! curl -sk -m 10 -o /dev/null "https://$DOMAIN/" || die "$DOMAIN 이 아직 응답한다. 옛 서버의 앱을 먼저 멈춘다"
  # 응답이 없어도 nginx만 죽었을 수 있어 사람의 확인을 받는다
  [ "${OLD_SERVER_STOPPED:-}" = 1 ] || die "옛 서버가 삭제·중지됐는지 확인하고 sudo OLD_SERVER_STOPPED=1 bash setup-prod.sh ... 로 실행한다"
fi

install_base
[ -d "$APP/.git" ] || as_ubuntu git clone "$REPO_URL" "$APP"
as_ubuntu git -C "$APP" fetch -q origin main
as_ubuntu git -C "$APP" checkout -q -f --detach FETCH_HEAD
"$APP/iac/aws/scripts/install-svc.sh"
# 두 서버가 같은 이름(Host=svc)으로 지표를 보내면 섞이므로 앱까지 정상일 때만 끝에서 다시 넣는다
rm -f /etc/cron.d/devine-metrics
as_ubuntu /usr/local/bin/devine-env.sh fetch
fetch_cert

if [ $# -eq 0 ]; then
  echo "준비 완료. 앱은 띄우지 않았다"
  exit 0
fi

# 실패한 서버에 앱이 남으면 옛 서버를 다시 켰을 때 스케줄러가 겹치고, 재실행도 막힌다
# nginx는 지운다. 남겨 두면 cert의 post-hook이 앱 없이 켜서 재시작을 반복한다
stop_all() {
  docker ps -q --filter name=^devine- | xargs -r docker stop > /dev/null
  docker rm -f devine-nginx > /dev/null 2>&1 || true
}
trap 'stop_all; echo "실패해서 앱을 모두 멈췄다" >&2' EXIT
as_ubuntu /usr/local/bin/devine-deploy.sh deploy api "$1"
as_ubuntu /usr/local/bin/devine-deploy.sh deploy realtime "$2"
as_ubuntu /usr/local/bin/devine-deploy.sh deploy ai "$3"
as_ubuntu /usr/local/bin/devine-deploy.sh nginx
curl -fsS --retry 10 --retry-delay 2 --retry-all-errors --resolve "$DOMAIN:443:127.0.0.1" -o /dev/null "https://$DOMAIN/actuator/health" \
  || die "앱은 떴지만 nginx를 거친 https 확인에 실패했다"
install -m 644 "$APP/iac/aws/scripts/devine-metrics.cron" /etc/cron.d/devine-metrics
trap - EXIT
echo "복구 완료(이 서버 안에서 https 정상). 남은 일: ① 고정 IP를 이 서버로 옮긴다 ② 옛 서버의 Name 태그를 바꾸고 이 서버를 devine-prod-instance로 한다(둘이면 배포가 두 서버로 나간다) ③ setup-prod.sh cert ④ iac/aws/envs/prod에서 terraform apply(알람이 새 서버를 보게). 앱보다 먼저 cert를 했으면 ①③은 끝난 것이다"
