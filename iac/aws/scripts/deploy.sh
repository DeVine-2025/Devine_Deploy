#!/bin/bash
# 사용: deploy.sh deploy <api|realtime|ai> <커밋 SHA 태그> | deploy.sh nginx(띄운다. 설정이 바뀌었으면 다시 만들어 잠깐 끊긴다) | deploy.sh status
# 운영 svc에서 서비스 하나를 digest로 고정해 교체하고, 헬스 체크에 실패하면 직전 이미지로 되돌린다
# SSM 문서 devine-prod-deploy가 ubuntu 사용자로 부른다. 출력은 퍼블릭 Actions 로그에 남으므로 컨테이너 로그는 서버 파일에만 쓴다
set -euo pipefail
APP=${APP:-/home/ubuntu/Devine_Deploy}
STATE=${STATE:-/var/lib/devine/deploy}
IMAGES=$STATE/images.env
touch "$IMAGES"

dc() {
  local files=(-f "$APP/service/docker-compose.yml" -f "$APP/service/docker-compose.aws.yml")
  # 로그 전송 비상 끄기: no-awslogs 파일이 있으면 기본 json-file로 띄운다
  [ -e "$STATE/no-awslogs" ] || [ ! -f "$APP/service/docker-compose.awslogs.yml" ] || files+=(-f "$APP/service/docker-compose.awslogs.yml")
  docker compose --project-directory "$APP/service" \
    --env-file "$APP/service/.env" --env-file "$IMAGES" "${files[@]}" "$@"
}

if [ "${1:-}" = status ]; then
  docker ps --filter name=devine- --format '{{.Names}}\t{{.Image}}\t{{.Status}}'
  tail -n 10 "$STATE/history.log" 2> /dev/null || true
  exit 0
fi

# ubuntu 전용 디렉터리에 두어 root·ubuntu가 번갈아 만들어 권한이 엇갈리지 않게 한다. 대기 300초는 SSM 제한(1200초) 안에 롤백까지 끝내기 위함
lock() {
  exec 9> "$STATE/deploy.lock"
  flock -w 300 9 || { echo "다른 배포가 300초 넘게 진행 중" >&2; exit 1; }
}

if [ "${1:-}" = nginx ]; then
  lock
  dc up -d --no-deps nginx
  exit 0
fi

[ "${1:-}" = deploy ] && [ $# -eq 3 ] || { echo "사용: deploy.sh deploy <service> <tag>" >&2; exit 2; }
svc=$2 tag=$3
[[ $svc =~ ^(api|realtime|ai)$ ]] || { echo "알 수 없는 서비스: $svc" >&2; exit 2; }
[[ $tag =~ ^[0-9a-f]{40}$ ]] || { echo "운영 태그는 커밋 SHA 40자: $tag" >&2; exit 2; }

lock
echo "== $(date -Is) $svc $tag"

git -C "$APP" fetch -q origin main
git -C "$APP" checkout -q -f --detach FETCH_HEAD
/usr/local/bin/devine-env.sh fetch

user=$(sed -n 's/^DOCKER_USERNAME=//p' "$APP/service/.env" | tr -d "\"'\r")
repo="$user/devine-$svc"
docker pull -q "$repo:$tag" > /dev/null
ref=$(docker image inspect --format '{{join .RepoDigests "\n"}}' "$repo:$tag" | awk -v p="$repo@sha256:" 'index($0, p) == 1 { print; exit }')
[ -n "$ref" ] || { echo "digest를 찾지 못함: $repo:$tag" >&2; exit 1; }

key="${svc^^}_IMAGE"
prev=$(docker inspect -f '{{.Image}}' "devine-$svc" 2> /dev/null || true)
[ -z "$prev" ] || docker tag "$prev" "$repo:previous"

set_image() {
  grep -v "^$key=" "$IMAGES" > "$IMAGES.tmp" || true
  echo "$key=$1" >> "$IMAGES.tmp"
  mv "$IMAGES.tmp" "$IMAGES"
}

healthy() {
  local s
  for _ in $(seq 1 100); do
    s=$(docker inspect -f '{{.State.Health.Status}}' "devine-$svc" 2> /dev/null || echo missing)
    [ "$s" = healthy ] && { echo "health: healthy"; return 0; }
    [ "$s" = unhealthy ] && { echo "health: unhealthy"; return 1; }
    sleep 3
  done
  echo "health: 시간 초과"
  return 1
}

# nginx upstream은 시작할 때 컨테이너 IP를 한 번만 찾으므로 교체 뒤 다시 읽힌다
reload_nginx() { [ "$svc" = ai ] || docker exec devine-nginx nginx -s reload || echo "경고: nginx reload 실패. 수동으로 docker exec devine-nginx nginx -s reload" >&2; }

record() { echo "$(date -Is) $svc $tag $ref deploy=$(git -C "$APP" rev-parse --short HEAD) $1" >> "$STATE/history.log"; }

set_image "$ref"
if dc up -d --no-deps "$svc" && healthy; then
  reload_nginx
  record OK
  docker image prune -f > /dev/null
  echo "$svc 배포 완료: $ref"
  exit 0
fi

log="$STATE/fail-$svc-$(date +%Y%m%dT%H%M%S).log"
(umask 077 && docker logs --tail 200 "devine-$svc" > "$log" 2>&1) || true
echo "헬스 체크 실패. 컨테이너 로그는 서버 $log"
if [ -n "$prev" ]; then
  echo "직전 이미지로 되돌림"
  set_image "$repo:previous"
  if dc up -d --no-deps "$svc" && healthy; then reload_nginx; else echo "되돌린 이미지도 정상이 아님" >&2; fi
fi
record FAIL
exit 1
