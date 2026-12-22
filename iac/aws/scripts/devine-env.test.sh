#!/bin/bash
# devine-env.sh fetch 시험(운영 서버와 같은 python 3.10): 경로별 배정, 권한, 실패·여러 줄 값이면 기존 파일 유지
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

docker run --rm -i -v "$here:/s:ro" python:3.10-slim bash -s <<'EOF'
set -euo pipefail
mkdir -p /fx /bin2 /app
cat > /bin2/aws <<'SH'
#!/bin/bash
# 가짜 aws: --path 값에 맞는 고정 JSON. FAIL_PATH와 같으면 실패
for ((i = 1; i <= $#; i++)); do [ "${!i}" = --path ] && { j=$((i + 1)); path=${!j}; }; done
[ "${FAIL_PATH:-}" = "$path" ] && { echo "AccessDenied" >&2; exit 254; }
cat "/fx/${path##*/}.json"
SH
chmod +x /bin2/aws
export PATH=/bin2:$PATH APP=/app
p() { printf '{"Name":"/devine/prod/%s/%s","Value":"%s"}' "$1" "$2" "$3"; }
echo "[$(p compose DOCKER_USERNAME devine),$(p compose API_PORT 8080)]" > /fx/compose.json
echo "[$(p common POSTGRES_PASSWORD \\\"p@ss\\\"),$(p common CLERK_ISSUER_URI https://x)]" > /fx/common.json
echo "[$(p api CLERK_SECRET_KEY sk_1),$(p api OPENAI_API_KEY o1)]" > /fx/api.json
echo "[$(p realtime SSE_CONN_MAX 50)]" > /fx/realtime.json
echo "[$(p ai OPENAI_API_KEY o1),$(p ai LOG_LEVEL INFO)]" > /fx/ai.json

fail() { echo "FAIL: $*"; exit 1; }
bash /s/devine-env.sh fetch
grep -qx 'POSTGRES_PASSWORD="p@ss"' /app/env/api.env || fail "따옴표 포함 값 유지"
grep -qx 'CLERK_SECRET_KEY=sk_1' /app/env/api.env || fail "api 전용"
grep -q POSTGRES /app/env/realtime.env || fail "realtime은 common을 받는다"
grep -q -E 'POSTGRES|CLERK' /app/env/ai.env && fail "ai는 common·api를 받지 않는다"
grep -q -E 'POSTGRES|SK_|SECRET' /app/.env && fail ".env에는 compose 값만"
[ "$(stat -c %a /app/env/api.env)" = 600 ] || fail "권한 600"
[ "$(stat -c %a /app/env)" = 700 ] || fail "디렉터리 700"
before=$(cat /app/env/api.env /app/.env | md5sum)

leftover() { find /tmp -mindepth 1 -maxdepth 1 -type d -name 'tmp.*' | wc -l; }
base=$(leftover)
if FAIL_PATH=/devine/prod/realtime bash /s/devine-env.sh fetch 2> /dev/null; then fail "조회 실패면 실패해야 한다"; fi
[ "$(leftover)" = "$base" ] || fail "조회 실패 시 비밀값 임시 디렉터리가 남는다"
[ "$(cat /app/env/api.env /app/.env | md5sum)" = "$before" ] || fail "조회 실패 시 기존 파일 유지"

echo '[{"Name":"/devine/prod/ai/X","Value":"a\nb"}]' > /fx/ai.json
if bash /s/devine-env.sh fetch 2> /dev/null; then fail "여러 줄 값이면 실패해야 한다"; fi
[ "$(cat /app/env/api.env /app/.env | md5sum)" = "$before" ] || fail "여러 줄 값 시 기존 파일 유지"

if bash /s/devine-env.sh reload nope 2> /dev/null; then fail "알 수 없는 서비스는 거부"; fi
echo PASS
EOF
