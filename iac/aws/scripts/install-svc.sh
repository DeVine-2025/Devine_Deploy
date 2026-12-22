#!/bin/bash
# 운영 svc 서버 설정 설치(root로 실행). 배포 레포 체크아웃(/home/ubuntu/Devine_Deploy)의 스크립트를 제자리에 둔다
# 지금 서버에도, 인스턴스를 새로 만들 때(5단계)도 같은 스크립트를 쓴다
set -euo pipefail
APP=${APP:-/home/ubuntu/Devine_Deploy}
S="$APP/iac/aws/scripts"
install -m 755 "$S/devine-env.sh" /usr/local/bin/devine-env.sh
install -m 755 "$S/deploy.sh" /usr/local/bin/devine-deploy.sh
install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
install -m 755 "$S/devine-cert-to-ssm.sh" /etc/letsencrypt/renewal-hooks/deploy/devine-cert-to-ssm.sh
install -d -m 700 -o ubuntu -g ubuntu /var/lib/devine/deploy
echo "installed"
