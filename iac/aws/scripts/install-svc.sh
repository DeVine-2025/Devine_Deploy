#!/bin/bash
# 운영 svc 서버 설정 설치(root로 실행). 배포 레포 체크아웃(/home/ubuntu/Devine_Deploy)의 스크립트를 제자리에 둔다
# 지금 서버에도, 인스턴스를 새로 만들 때(setup-prod.sh)도 같은 스크립트를 쓴다
set -euo pipefail
APP=${APP:-/home/ubuntu/Devine_Deploy}
S="$APP/iac/aws/scripts"
install -m 755 "$S/devine-env.sh" /usr/local/bin/devine-env.sh
install -m 755 "$S/deploy.sh" /usr/local/bin/devine-deploy.sh
install -m 755 "$S/devine-metrics.sh" /usr/local/bin/devine-metrics.sh
install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
install -m 755 "$S/devine-cert-to-ssm.sh" /etc/letsencrypt/renewal-hooks/deploy/devine-cert-to-ssm.sh
install -m 755 "$S/devine-nginx-sync.sh" /etc/letsencrypt/renewal-hooks/deploy/devine-nginx-sync.sh
install -d -m 700 -o ubuntu -g ubuntu /var/lib/devine/deploy
install -d -m 700 -o ubuntu -g ubuntu /var/lib/devine/metrics
install -m 644 "$S/devine-metrics.cron" /etc/cron.d/devine-metrics
# 컨테이너 사용자만 쓴다(api·realtime 100:101, ai 1000:1000. 이미지의 사용자와 같아야 한다)
install -d -m 755 /var/log/devine
install -d -m 750 -o 100 -g 101 /var/log/devine/api /var/log/devine/realtime
install -d -m 750 -o 1000 -g 1000 /var/log/devine/ai
echo "installed"
