# ── svc: nginx(TLS 종료) + api·realtime·ai ──
apt-get install -y certbot
install -d -m 755 /var/www/certbot

install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/10-nginx-reload.sh <<'SH'
#!/bin/bash
docker exec devine-nginx nginx -s reload
SH
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/10-nginx-reload.sh

cat > /opt/devine/bin/setup-cert.sh <<'SH'
#!/bin/bash
# 최초 발급용. DNS가 NLB를 가리킨 뒤, nginx를 띄우기 전에 실행한다.
# 임시 컨테이너가 80에서 webroot를 내보내므로 갱신 설정도 webroot로 남고, 이후 갱신은 certbot.timer가 nginx를 통해 한다
set -euo pipefail
. /etc/devine.conf
if [ -d "/etc/letsencrypt/live/$DOMAIN" ]; then
  echo "이미 있음: $DOMAIN"
  exit 0
fi
docker run -d --rm --name devine-acme -p 80:80 -v /var/www/certbot:/usr/share/nginx/html:ro nginx:alpine
trap 'docker stop devine-acme >/dev/null 2>&1 || true' EXIT
# NLB 헬스 체크(10초 간격)가 정상으로 바뀌기 전에는 트래픽이 오지 않는다(QA에서 20초 걸림)
sleep 45
# Let's Encrypt 만료 안내 메일은 중단됐으므로 이메일 없이 등록한다
certbot certonly --webroot -w /var/www/certbot -d "$DOMAIN" --register-unsafely-without-email --agree-tos --non-interactive
SH
chmod 755 /opt/devine/bin/setup-cert.sh

# 앱이 파일 로그를 쓰는 동안만 필요하다. 컨테이너 사용자 UID(api·realtime: spring 100:101, ai: appuser 1000)에 맞춘다(777 금지)
install -d -m 755 /opt/devine/app/service/logs
install -d -m 755 -o 100 -g 101 /opt/devine/app/service/logs/api /opt/devine/app/service/logs/realtime
install -d -m 755 -o 1000 -g 1000 /opt/devine/app/service/logs/ai

echo "=== svc 초기화 끝 ($ENV) ==="
