#!/bin/bash
# backup-db.sh 시험: 쓰기가 계속되는 중에도 덤프와 행 수가 같은 시점인지, 덤프가 복원되는지, 실패 시 재시도 후 실패로 끝나는지
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
db=devine-postgres-bt
out=$(mktemp -d)
writer=
cleanup() { [ -z "$writer" ] || kill "$writer" 2> /dev/null || true; docker rm -f "$db" > /dev/null 2>&1 || true; rm -rf "$out"; }
trap cleanup EXIT

docker run -d --name "$db" -e POSTGRES_USER=u -e POSTGRES_PASSWORD=p -e POSTGRES_DB=devine pgvector/pgvector:pg17 > /dev/null
until docker exec "$db" pg_isready -U u -d devine -q 2>/dev/null; do sleep 1; done
sleep 2
psql_() { docker exec -i "$db" psql -U u -d devine -qAtX -v ON_ERROR_STOP=1 "$@"; }
psql_ -c "CREATE TABLE member(id serial PRIMARY KEY, name text); CREATE TABLE report(id serial PRIMARY KEY, body text);
          INSERT INTO member(name) SELECT md5(g::text) FROM generate_series(1, 300000) g;
          INSERT INTO report(body) SELECT repeat('x', 200) FROM generate_series(1, 50000) g;"

# 덤프하는 동안 계속 쓴다. 덤프와 행 수가 다른 시점이면 복원 결과가 행 수 파일과 어긋난다
( while true; do psql_ -c "INSERT INTO member(name) VALUES ('w'); INSERT INTO report(body) VALUES ('w');" 2>/dev/null || true; done ) &
writer=$!

cat > "$out/aws" <<'EOF'
#!/bin/sh
for a; do :; done
eval "src=\${$(($# - 1))}"
cp "$src" "/out/$(basename "$a")"
EOF
chmod +x "$out/aws"

run() {
  docker run --rm -v /var/run/docker.sock:/var/run/docker.sock -v "$here:/s:ro" -v "$out:/out" \
    -e PATH="/out:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" -e CONTAINER -e RETRIES -e RETRY_WAIT \
    docker:24-cli sh -c 'apk add -q bash coreutils > /dev/null && bash /s/backup-db.sh "$@"' sh "$@"
}

CONTAINER=$db run --once
kill "$writer"; wait "$writer" 2>/dev/null || true

dump=$(ls "$out"/*.dump); counts=$(ls "$out"/*.counts.tsv)
echo "--- 행 수 파일"; cat "$counts"
grep -q '^member|3000' "$counts" || { echo "FAIL: 행 수가 이상하다"; exit 1; }

psql_ -c "CREATE DATABASE restored;"
docker exec -i "$db" pg_restore -U u -d restored --no-owner < "$dump"
restored=$(docker exec -i "$db" psql -U u -d restored -qAtX -c "SELECT 'member|' || count(*) FROM member UNION ALL SELECT 'report|' || count(*) FROM report ORDER BY 1;")
echo "--- 복원 결과"; echo "$restored"
[ "$restored" = "$(cat "$counts")" ] || { echo "FAIL: 복원 행 수가 행 수 파일과 다르다"; exit 1; }
live=$(psql_ -c "SELECT count(*) FROM member;")
[ "$live" -gt "$(grep '^member|' "$counts" | cut -d'|' -f2)" ] || { echo "FAIL: 덤프 중 쓰기가 일어나지 않아 시점 일치를 시험하지 못했다"; exit 1; }

echo "--- 실패 시 재시도"
if CONTAINER=nope RETRIES=2 RETRY_WAIT=0 run 2> "$out/err"; then echo "FAIL: 실패해야 한다"; exit 1; fi
n=$(grep -c '백업 실패' "$out/err")
[ "$n" -eq 3 ] || { echo "FAIL: 시도 횟수 $n (기대 3)"; cat "$out/err"; exit 1; }

[ "$(grep '^COUNT_SQL=' "$here/backup-db.sh")" = "$(grep '^COUNT_SQL=' "$here/restore-check.sh")" ] || { echo "FAIL: 두 스크립트의 행 수 쿼리가 다르다"; exit 1; }

echo "PASS"
