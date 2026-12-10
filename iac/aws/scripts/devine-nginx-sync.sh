#!/bin/sh
set -eu

# certbot deploy hook: /etc/letsencrypt/renewal-hooks/deploy/ 에 둔다.
# nginx 컨테이너는 /etc/letsencrypt를 마운트하지 않으므로 갱신된 인증서를 compose 쪽으로 복사한다.

# api.devine.kr 인증서가 갱신된 경우에만 실행
[ "${RENEWED_LINEAGE:-}" = "/etc/letsencrypt/live/api.devine.kr" ] || exit 0

SRC="$RENEWED_LINEAGE"
DEST="/home/ubuntu/Devine_Deploy/service/nginx/ssl/live/api.devine.kr"

install -d -m 755 "$DEST"
install -m 644 "$SRC/fullchain.pem" "$DEST/fullchain.pem"
install -m 600 "$SRC/privkey.pem" "$DEST/privkey.pem"

logger -t certbot-deploy "Updated Docker Nginx certificate for api.devine.kr"
