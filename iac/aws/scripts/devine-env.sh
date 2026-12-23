#!/bin/bash
# 운영 설정을 Parameter Store(/devine/prod/*)에서 받아 compose용 .env와 서비스별 env/<service>.env(600)를 만든다
#   devine-env.sh fetch             : 파일만 다시 만든다. 받기에 실패하면 기존 파일을 그대로 둔다
#   devine-env.sh reload <service>  : fetch 후 지금 실행 중인 이미지 그대로 그 서비스만 다시 띄운다
# 경로: compose → .env(compose 치환용, 모든 컨테이너에 들어가므로 비밀값을 두지 않는다), common → api·realtime, api·realtime·ai → 각 서비스
set -euo pipefail

APP=${APP:-/home/ubuntu/Devine_Deploy/service}
REGION=${REGION:-ap-northeast-2}
PREFIX=${PREFIX:-/devine/prod}

render() {
  # 값은 .env에 쓰던 그대로(따옴표 포함) 저장돼 있어 그대로 이어 붙인다
  python3 -c '
import json, sys
for p in sorted(json.load(sys.stdin), key=lambda p: p["Name"]):
    name, value = p["Name"], p["Value"]
    if "\n" in value:
        sys.exit(name + ": 여러 줄 값은 env 파일에 쓸 수 없다")
    print(name.rsplit("/", 1)[1] + "=" + value)
'
}

params() {
  aws ssm get-parameters-by-path --region "$REGION" --path "$PREFIX/$1" --with-decryption \
    --query 'Parameters[].{Name:Name,Value:Value}' --output json | render
}

fetch() {
  tmp=$(mktemp -d)
  # 오류로 끝나면 RETURN이 돌지 않아 EXIT도 건다(비밀값이 든 디렉터리)
  trap 'rm -rf "$tmp"' RETURN EXIT
  params compose > "$tmp/.env"
  params common > "$tmp/common"
  for s in api realtime ai; do params "$s" > "$tmp/$s"; done
  { cat "$tmp/common"; cat "$tmp/api"; } > "$tmp/api.env"
  { cat "$tmp/common"; cat "$tmp/realtime"; } > "$tmp/realtime.env"
  cp "$tmp/ai" "$tmp/ai.env"
  for f in .env api.env realtime.env ai.env; do
    [ -s "$tmp/$f" ] || { echo "$f 가 비었다. 기존 파일을 그대로 둔다" >&2; return 1; }
  done

  install -d -m 700 "$APP/env"
  for s in api realtime ai; do install -m 600 "$tmp/$s.env" "$APP/env/$s.env"; done
  install -m 600 "$tmp/.env" "$APP/.env"
  echo "fetched: .env $(wc -l < "$APP/.env"), api $(wc -l < "$APP/env/api.env"), realtime $(wc -l < "$APP/env/realtime.env"), ai $(wc -l < "$APP/env/ai.env") keys"
}

reload() {
  local svc=$1 cid img user
  case "$svc" in api | realtime | ai) ;; *) echo "서비스: api | realtime | ai" >&2; exit 2 ;; esac
  cd "$APP"
  exec 9> /var/lib/devine/deploy/deploy.lock
  flock -w 300 9 || { echo "다른 배포가 진행 중" >&2; exit 1; }

  cid=$(docker compose ps -q "$svc")
  [ -n "$cid" ] || { echo "$svc 컨테이너가 없다" >&2; exit 1; }
  img=$(docker inspect --format '{{.Image}}' "$cid")
  fetch

  # 태그·digest는 배포 때만 정해지므로, 지금 이미지 ID에 태그를 붙여 같은 이미지로 다시 띄운다(images.env보다 환경 변수가 우선)
  user=$(sed -n 's/^DOCKER_USERNAME=//p' .env | tr -d "\"'\r")
  docker tag "$img" "$user/devine-$svc:running"
  local files=(-f docker-compose.yml -f docker-compose.aws.yml)
  # deploy.sh와 같은 비상 끄기 스위치
  [ -e /var/lib/devine/deploy/no-awslogs ] || [ ! -f docker-compose.awslogs.yml ] || files+=(-f docker-compose.awslogs.yml)
  env "${svc^^}_IMAGE=$user/devine-$svc:running" DOCKER_IMAGE_TAG=running \
    docker compose "${files[@]}" up -d --no-deps --force-recreate "$svc"
  [ "$(docker inspect --format '{{.Image}}' "$(docker compose ps -q "$svc")")" = "$img" ] \
    || { echo "다른 이미지로 떴다" >&2; exit 1; }
  for _ in $(seq 100); do
    case "$(docker inspect --format '{{.State.Health.Status}}' "$(docker compose ps -q "$svc")")" in
      healthy)
        # deploy.sh와 같은 이유: nginx upstream은 시작할 때 IP를 한 번만 찾는다
        [ "$svc" = ai ] || docker exec devine-nginx nginx -s reload \
          || echo "경고: nginx reload 실패. 수동으로 docker exec devine-nginx nginx -s reload" >&2
        echo "$svc reloaded"; return 0 ;;
      unhealthy) break ;;
    esac
    sleep 3
  done
  echo "$svc 가 healthy가 되지 않았다. docker compose logs $svc 확인" >&2
  exit 1
}

case "${1:-}" in
  fetch) fetch ;;
  reload) reload "${2:-}" ;;
  *) echo "사용: $0 fetch | reload <api|realtime|ai>" >&2; exit 2 ;;
esac
