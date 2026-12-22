#!/bin/bash
# certbot deploy 훅: 갱신된 api.devine.kr 인증서를 Parameter Store /devine/prod/tls/api.devine.kr/{cert,chain,privkey}(SecureString)에 올린다
# 서버를 새로 만들 때(교체·복구) 인증서를 받아 가기 위함. 표준 등급 한도(4KB)라 fullchain 대신 cert와 chain을 나눠 둔다
set -euo pipefail
LINEAGE=/etc/letsencrypt/live/api.devine.kr
[ "${RENEWED_LINEAGE:-}" = "$LINEAGE" ] || exit 0

for f in cert chain privkey; do
  [ "$(stat -c %s "$LINEAGE/$f.pem")" -le 4096 ] || { logger -t devine-cert "$f.pem 이 4KB를 넘어 올리지 못했다"; exit 1; }
  aws ssm put-parameter --region ap-northeast-2 --name "/devine/prod/tls/api.devine.kr/$f" --type SecureString \
    --overwrite --value "file://$LINEAGE/$f.pem" > /dev/null
done
logger -t devine-cert "api.devine.kr 인증서를 Parameter Store에 올렸다"
