#!/bin/bash
# 사용: deploy.sh deploy <api|realtime|ai> <이미지 태그> | deploy.sh status
# svc 서버에서 서비스 하나를 digest로 고정해 교체하고, 헬스 체크에 실패하면 직전 이미지로 되돌린다
set -euo pipefail
. /etc/devine.conf
export DOMAIN

APP=/opt/devine/app
STATE=/var/lib/devine/deploy
IMAGES=$STATE/images.env
install -d -m 700 "$STATE"
touch "$IMAGES"

dc() {
  docker compose --project-directory "$APP/service" \
    --env-file "$APP/service/.env" --env-file "$IMAGES" \
    -f "$APP/service/docker-compose.yml" -f "$APP/service/docker-compose.oci.yml" "$@"
}

if [ "${1:-}" = status ]; then
  docker ps --filter name=devine- --format '{{.Names}}\t{{.Image}}\t{{.Status}}'
  tail -n 10 "$STATE/history.log" 2>/dev/null || true
  exit 0
fi

[ "${1:-}" = deploy ] && [ $# -eq 3 ] || { echo "사용: deploy.sh deploy <service> <tag>" >&2; exit 2; }
svc=$2 tag=$3
[[ $svc =~ ^(api|realtime|ai)$ ]] || { echo "알 수 없는 서비스: $svc" >&2; exit 2; }
if [ "$ENV" = qa ]; then re='^qa-[0-9a-f]{40}$'; else re='^[0-9a-f]{40}$'; fi
[[ $tag =~ $re ]] || { echo "$ENV 에 맞지 않는 태그: $tag" >&2; exit 2; }

# SSH가 끊겨도 배포는 끝까지 가고 로그는 파일에 남는다
trap '' HUP PIPE
exec > >(tee -p -a "$STATE/deploy.log") 2>&1

exec 9>/run/lock/devine-deploy.lock
flock -w 900 9 || { echo "다른 배포가 900초 넘게 진행 중" >&2; exit 1; }
echo "== $(date -Is) $svc $tag"

git -C "$APP" fetch -q origin "${DEPLOY_BRANCH:-main}"
git -C "$APP" checkout -q -f --detach FETCH_HEAD
/opt/devine/bin/fetch-env.sh "devine-$ENV-svc-env" "$APP/service/.env"

user=$(sed -n 's/^DOCKER_USERNAME=//p' "$APP/service/.env" | tr -d '"\r')
repo="$user/devine-$svc"
docker pull -q "$repo:$tag"
ref=$(docker image inspect --format '{{join .RepoDigests "\n"}}' "$repo:$tag" | awk -v p="$repo@sha256:" 'index($0, p) == 1 { print; exit }')
[ -n "$ref" ] || { echo "digest를 찾지 못함: $repo:$tag" >&2; exit 1; }

key="${svc^^}_IMAGE"
prev=$(sed -n "s/^$key=//p" "$IMAGES")
[ -n "$prev" ] || prev=$(docker inspect -f '{{.Config.Image}}' "devine-$svc" 2>/dev/null || true)

set_image() {
  grep -v "^$key=" "$IMAGES" > "$IMAGES.tmp" || true
  echo "$key=$1" >> "$IMAGES.tmp"
  mv "$IMAGES.tmp" "$IMAGES"
}

healthy() {
  local s
  for _ in $(seq 1 80); do
    s=$(docker inspect -f '{{.State.Health.Status}}' "devine-$svc" 2>/dev/null || echo missing)
    echo "health: $s"
    [ "$s" = healthy ] && return 0
    [ "$s" = unhealthy ] && return 1
    sleep 3
  done
  return 1
}

# nginx upstream은 시작할 때 컨테이너 IP를 한 번만 찾으므로 교체 뒤 다시 읽힌다
reload_nginx() { [ "$svc" = ai ] || docker exec devine-nginx nginx -s reload; }

record() { echo "$(date -Is) $svc $tag $ref deploy=$(git -C "$APP" rev-parse --short HEAD) $1" >> "$STATE/history.log"; }

set_image "$ref"
if dc up -d --no-deps "$svc" && healthy; then
  reload_nginx
  record OK
  docker image prune -af > /dev/null
  echo "$svc 배포 완료: $ref"
  exit 0
fi

docker logs --tail 100 "devine-$svc" || true
if [ -n "$prev" ]; then
  echo "헬스 체크 실패, 되돌림: $prev"
  set_image "$prev"
  dc up -d --no-deps "$svc" && healthy && reload_nginx || echo "되돌린 이미지도 정상이 아님" >&2
fi
record FAIL
exit 1
