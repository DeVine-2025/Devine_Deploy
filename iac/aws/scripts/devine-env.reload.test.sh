#!/bin/bash
# devine-env.sh reload 뒤 nginx가 새 컨테이너로 요청을 보내는지 시험한다. 앞 번호 IP가 비어 있으면 재생성된 api가 다른 IP를 받는다
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ -z "$(docker ps -aq --filter name='^devine-nginx$')" ] || { echo "로컬에 devine-nginx 컨테이너가 있어 시험할 수 없다" >&2; exit 1; }

docker run --rm -i -v /var/run/docker.sock:/var/run/docker.sock -v "$here:/s:ro" docker:cli \
  sh -c 'apk add -q bash python3 flock >/dev/null && bash -s' <<'EOF'
set -euo pipefail
mkdir -p /fx /bin2 /app /var/lib/devine/deploy
cat > /bin2/aws <<'SH'
#!/bin/bash
for ((i = 1; i <= $#; i++)); do [ "${!i}" = --path ] && { j=$((i + 1)); path=${!j}; }; done
cat "/fx/${path##*/}.json"
SH
chmod +x /bin2/aws
export PATH=/bin2:$PATH APP=/app
echo '[{"Name":"/devine/prod/compose/DOCKER_USERNAME","Value":"e2test"}]' > /fx/compose.json
for s in common api realtime ai; do echo "[{\"Name\":\"/devine/prod/$s/X\",\"Value\":\"1\"}]" > /fx/$s.json; done

cat > /app/docker-compose.yml <<'YML'
name: e2test
configs:
  site:
    content: |
      upstream api { server api:8080; }
      server { listen 80; location / { proxy_pass http://api; } }
services:
  filler:
    image: busybox
    command: sleep 600
  api:
    image: busybox
    command: sh -c 'mkdir -p /w && echo ok > /w/index.html && httpd -f -p 8080 -h /w'
    healthcheck: { test: [CMD, "true"], interval: 1s }
    depends_on: [filler]
  nginx:
    image: nginx:alpine
    container_name: devine-nginx
    configs: [{ source: site, target: /etc/nginx/conf.d/default.conf }]
    depends_on: [api]
YML
echo 'services: { api: { image: "${API_IMAGE:-busybox}" } }' > /app/docker-compose.aws.yml

cd /app
cleanup() { docker compose down -t 0 > /dev/null 2>&1; docker image rm e2test/devine-api:running > /dev/null 2>&1 || true; }
trap cleanup EXIT
docker compose up -d --quiet-pull > /dev/null 2>&1
ip() { docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$(docker compose ps -q api)"; }
code() { docker exec devine-nginx curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1/ || true; }
for _ in $(seq 20); do [ "$(code)" = 200 ] && break; sleep 1; done
[ "$(code)" = 200 ] || { echo "FAIL: 준비 단계에서 nginx → api 200이 아니다"; exit 1; }

before=$(ip)
docker compose rm -sf filler > /dev/null 2>&1
bash /s/devine-env.sh reload api > /dev/null
after=$(ip)
[ "$before" != "$after" ] || { echo "FAIL: 시나리오 재현 실패(api가 같은 IP $after 를 받았다)"; exit 1; }
got=$(code)
[ "$got" = 200 ] || { echo "FAIL: api IP가 $before → $after 로 바뀐 뒤 nginx 응답 $got"; exit 1; }
echo "PASS (api IP $before → $after, nginx 200)"
EOF
