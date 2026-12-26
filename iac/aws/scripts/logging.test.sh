#!/bin/bash
# 운영과 같은 Docker(29.5.2) 격리 환경에서: CloudWatch에 닿지 못할 때 awslogs로 배포·롤백·비상 스위치가 되는지, 운영 compose 병합 결과, nginx 설정을 시험한다
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../.." && pwd)
docker run -d --rm --privileged --name e2dind -v "$repo:/repo:ro" docker:29.5.2-dind > /dev/null
trap 'docker rm -f e2dind > /dev/null' EXIT
for _ in $(seq 60); do docker exec e2dind docker info > /dev/null 2>&1 && break; sleep 1; done
docker exec e2dind sh -c 'apk add -q bash python3 openssl > /dev/null'

docker exec -i e2dind bash -s <<'IN'
set -euo pipefail
fail() { echo "FAIL: $*"; exit 1; }
echo "Docker $(docker version -f '{{.Server.Version}}'), compose $(docker compose version --short)"

# 이 환경이 CloudWatch에 닿지 못함을 먼저 확인한다(blocking은 시작 실패해야 한다)
if docker run --rm --log-driver awslogs --log-opt awslogs-region=ap-northeast-2 --log-opt awslogs-group=/x busybox true 2> /dev/null; then
  fail "blocking awslogs가 시작됐다. CloudWatch 불통 환경이 아니다"
fi

cp -r /repo/service /tmp/svc && cd /tmp/svc && : > .env
DOCKER_USERNAME=x docker compose -f docker-compose.yml -f docker-compose.aws.yml -f docker-compose.awslogs.yml config --format json 2> /dev/null > /tmp/cfg.json
python3 - <<'PY'
import json
c = json.load(open("/tmp/cfg.json"))["services"]
for s in ("nginx", "api", "realtime", "ai"):
    lg, o = c[s]["logging"], c[s]["logging"]["options"]
    assert lg["driver"] == "awslogs" and o["mode"] == "non-blocking" and o["awslogs-group"] == f"/devine/prod/{s}", (s, lg)
    assert not {"max-size", "max-file"} & o.keys(), (s, o)
    targets = {v["target"]: v.get("source", "") for v in c[s].get("volumes", [])}
    assert "/var/log/nginx" not in targets, (s, targets)
    if s != "nginx":
        assert targets.get("/app/logs") == f"/var/log/devine/{s}", (s, targets)
for s in ("api", "realtime"):
    e = c[s]["environment"]
    assert e.get("JAVA_TOOL_OPTIONS") == "-XX:+UseSerialGC -Xmx230m" and e.get("TZ") == "Asia/Seoul", (s, e)
assert "JAVA_TOOL_OPTIONS" not in c["ai"]["environment"], c["ai"]["environment"]
print("compose 병합: 4개 서비스 awslogs(non-blocking)만, nginx 로그 파일 없음, 앱 로그 /var/log/devine, api·realtime JVM 옵션 고정")
PY

mkdir -p /tmp/ssl/live/api.devine.kr && openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=api.devine.kr \
  -keyout /tmp/ssl/live/api.devine.kr/privkey.pem -out /tmp/ssl/live/api.devine.kr/fullchain.pem 2> /dev/null
docker run --rm --add-host api:127.0.0.1 --add-host realtime:127.0.0.1 --add-host ai:127.0.0.1 \
  -v /tmp/svc/nginx/conf.d:/etc/nginx/conf.d:ro -v /tmp/ssl:/etc/nginx/ssl:ro nginx:1.31.9 nginx -t 2>&1 | tail -1 | grep -q successful \
  || fail "nginx -t 실패"
echo "nginx -t 통과"

AWSLOGS=1 bash /repo/iac/aws/scripts/deploy.test.sh
IN
