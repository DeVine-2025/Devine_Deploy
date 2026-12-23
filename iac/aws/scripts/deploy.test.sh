#!/bin/bash
# deploy.sh 시험: 정상 배포 → 헬스 실패 배포 시 직전 이미지로 되돌리고 FAIL을 기록하는지. 로컬 레지스트리(127.0.0.1:5055)를 쓴다
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ -z "$(docker ps -aq --filter name='^devine-ai$')" ] || { echo "로컬에 devine-ai 컨테이너가 있어 시험할 수 없다" >&2; exit 1; }
docker run -d --rm --name e2reg -p 127.0.0.1:5055:5000 registry:2 > /dev/null
trap 'docker rm -f e2reg > /dev/null' EXIT

docker run --rm -i -e AWSLOGS="${AWSLOGS:-}" -v /var/run/docker.sock:/var/run/docker.sock -v "$here:/s:ro" docker:cli \
  sh -c 'apk add -q bash git flock > /dev/null && bash -s' <<'EOF'
set -euo pipefail
R=localhost:5055/e2test
GOOD=$(printf 'a%.0s' {1..40}) BAD=$(printf 'b%.0s' {1..40})
export APP=/app STATE=/state
mkdir -p /state /bin2

# 시험이 로컬 Docker의 다른 이미지를 지우지 않게 prune만 막는다
cat > /bin2/docker <<'SH'
#!/bin/bash
[ "$1 $2" = "image prune" ] && exit 0
exec /usr/local/bin/docker "$@"
SH
printf '#!/bin/sh\necho DOCKER_USERNAME=%s > "$APP/service/.env"\n' "$R" > /usr/local/bin/devine-env.sh
chmod +x /bin2/docker /usr/local/bin/devine-env.sh
export PATH=/bin2:$PATH

build() { printf 'FROM busybox\nRUN %s\nCMD ["sleep","600"]\n' "$2" | docker build -q -t "$R/devine-ai:$1" - > /dev/null && docker push -q "$R/devine-ai:$1" > /dev/null; }
build "$GOOD" 'touch /ok'
build "$BAD" 'true'

git init -q --bare /origin.git
git init -q -b main /app && cd /app && mkdir service
cat > service/docker-compose.yml <<'YML'
name: e2deploy
services:
  ai:
    image: ${AI_IMAGE}
    container_name: devine-ai
    healthcheck: { test: [CMD, test, -f, /ok], interval: 1s, retries: 1, start_period: 0s }
YML
echo 'services: {}' > service/docker-compose.aws.yml
# AWSLOGS=1: CloudWatch에 닿지 못하는 awslogs(자격증명 없음, 닿지 않는 주소)로 배포·롤백이 되는지 본다
[ "$AWSLOGS" != 1 ] || cat > service/docker-compose.awslogs.yml <<'YML'
services:
  ai:
    logging:
      driver: awslogs
      options: { awslogs-region: ap-northeast-2, awslogs-group: /devine/test, awslogs-endpoint: "http://127.0.0.1:9", mode: non-blocking, max-buffer-size: 1m }
YML
git add -A && git -c user.email=t@t -c user.name=t commit -qm init && git remote add origin /origin.git && git push -q origin main

cleanup() {
  docker rm -f devine-ai > /dev/null 2>&1 || true
  docker network rm e2deploy_default > /dev/null 2>&1 || true
  docker image rm "$R/devine-ai:$GOOD" "$R/devine-ai:$BAD" "$R/devine-ai:previous" > /dev/null 2>&1 || true
}
trap cleanup EXIT
fail() { echo "FAIL: $*"; exit 1; }
running() { docker inspect -f '{{.Image}}' devine-ai; }

bash /s/deploy.sh deploy ai "$GOOD" > /tmp/out1 2>&1 || { cat /tmp/out1; fail "정상 배포가 실패"; }
good_id=$(docker image inspect -f '{{.Id}}' "$R/devine-ai:$GOOD")
[ "$(running)" = "$good_id" ] || fail "정상 배포 뒤 실행 이미지가 다르다"

if bash /s/deploy.sh deploy ai "$BAD" > /tmp/out2 2>&1; then cat /tmp/out2; fail "헬스 실패 배포가 성공으로 끝났다"; fi
grep -q "직전 이미지로 되돌림" /tmp/out2 || { cat /tmp/out2; fail "되돌림을 하지 않았다"; }
[ "$(running)" = "$good_id" ] || fail "되돌린 뒤 실행 이미지가 직전 이미지가 아니다"
[ "$(docker inspect -f '{{.State.Health.Status}}' devine-ai)" = healthy ] || fail "되돌린 컨테이너가 healthy가 아니다"
tail -1 /state/history.log | grep -q " $BAD .* FAIL$" || fail "이력에 FAIL이 남지 않았다"
ls /state/fail-ai-*.log > /dev/null 2>&1 || fail "실패 로그 파일이 없다"
grep -q "previous" /state/images.env || fail "images.env가 직전 이미지를 가리키지 않는다"
if [ "$AWSLOGS" = 1 ]; then
  logtype() { docker inspect -f '{{.HostConfig.LogConfig.Type}}' devine-ai; }
  [ "$(logtype)" = awslogs ] || fail "awslogs로 뜨지 않았다: $(logtype)"
  docker logs devine-ai > /dev/null 2>&1 || fail "awslogs 상태에서 docker logs 불가"
  touch /state/no-awslogs
  bash /s/deploy.sh deploy ai "$GOOD" > /tmp/out3 2>&1 || { cat /tmp/out3; fail "비상 스위치를 켠 배포가 실패"; }
  [ "$(logtype)" = json-file ] || fail "비상 스위치로 json-file이 되지 않았다: $(logtype)"
  echo "PASS awslogs(CloudWatch 불통)에서 배포·롤백, 비상 스위치로 json-file 복귀"
fi
echo "PASS (정상 배포 OK, 헬스 실패 → 직전 이미지로 복귀·healthy·FAIL 기록)"
EOF
