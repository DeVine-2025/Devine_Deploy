#!/bin/bash
# QA compose 병합 결과 시험. Docker 29.5.2 CLI(compose 5.x)로 본다. `!override`는 compose 2.24.4 이상이 필요하다
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../../.." && pwd)
cfg=$(mktemp)
trap 'rm -f "$cfg"' EXIT
docker run --rm -i -v "$repo/service:/src:ro" docker:29.5.2-cli sh -s <<'IN' > "$cfg"
set -e
cp -r /src /svc && cd /svc && : > .env
export DOCKER_USERNAME=x DOMAIN=dev.example API_PORT=8080 REALTIME_PORT=8081 FAST_PORT=8000
docker compose -f docker-compose.yml -f docker-compose.oci.yml config --format json
IN
python3 - "$cfg" <<'PY'
import json, sys
n = json.load(open(sys.argv[1]))["services"]["nginx"]
targets = {v["target"] for v in n["volumes"]}
assert "/var/log/nginx" not in targets, f"nginx 로그가 서버 파일로 쌓임: {sorted(targets)}"
assert {"/etc/nginx/conf.d", "/etc/nginx/templates", "/etc/letsencrypt", "/var/www/certbot"} <= targets, sorted(targets)
lg = n["logging"]
assert lg["driver"] == "json-file" and lg["options"] == {"max-size": "10m", "max-file": "3"}, lg
print("QA compose OK: nginx 로그는 json-file(10m×3), 설정·인증서 마운트 유지")
PY
