#!/bin/bash
# QA compose 병합 결과 시험. 서버와 같은 compose(Docker 29.5.2 CLI)로 본다
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../../../../.." && pwd)
docker run --rm -i -v "$repo/service:/src:ro" docker:29.5.2-cli sh -s <<'IN' > /tmp/devine-qa-cfg.json
set -e
cp -r /src /svc && cd /svc && : > .env
DOCKER_USERNAME=x DOMAIN=dev.example docker compose -f docker-compose.yml -f docker-compose.oci.yml config --format json 2> /dev/null
IN
python3 - /tmp/devine-qa-cfg.json <<'PY'
import json, sys
n = json.load(open(sys.argv[1]))["services"]["nginx"]
targets = {v["target"] for v in n["volumes"]}
assert "/var/log/nginx" not in targets, f"nginx 로그가 서버 파일로 쌓임: {sorted(targets)}"
assert {"/etc/nginx/conf.d", "/etc/nginx/templates", "/etc/letsencrypt", "/var/www/certbot"} <= targets, sorted(targets)
lg = n["logging"]
assert lg["driver"] == "json-file" and lg["options"] == {"max-size": "10m", "max-file": "3"}, lg
print("QA compose OK: nginx 로그는 json-file(10m×3), 설정·인증서 마운트 유지")
PY
