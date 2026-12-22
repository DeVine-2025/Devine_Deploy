#!/bin/bash
# 매일 DB를 pg_dump(custom 형식)로 받아 백업 버킷에 올린다. 같은 스냅샷에서 센 테이블별 행 수를 함께 올려 복원 검증이 정확히 대조할 수 있게 한다
# DB 서버는 S3 게이트웨이 엔드포인트로만 밖에 닿아 알림을 보낼 수 없다. 실패 감지는 backup-check 워크플로가 버킷의 최신 덤프 시각으로 한다
set -euo pipefail

BUCKET=${BUCKET:-devine-prod-db-backup}
REGION=${REGION:-ap-northeast-2}
CONTAINER=${CONTAINER:-devine-postgres}
RETRIES=${RETRIES:-3}
RETRY_WAIT=${RETRY_WAIT:-3600}

COUNT_SQL="SELECT table_name, (xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text FROM information_schema.tables WHERE table_schema = 'public' AND table_type = 'BASE TABLE' ORDER BY 1;"

once() {
  local snap line
  dir=$(mktemp -d /var/tmp/devine-db-XXXXXX)
  trap 'rm -rf "$dir"' EXIT

  # 덤프와 행 수가 같은 시점을 보도록 트랜잭션을 열어 둔 채 스냅샷을 내보낸다
  coproc PSQL { docker exec -i "$CONTAINER" sh -c 'exec psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -qAtX -v ON_ERROR_STOP=1'; }
  local rfd=${PSQL[0]} wfd=${PSQL[1]} pid=$PSQL_PID
  printf '%s\n' "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" "SELECT pg_export_snapshot();" >&"$wfd"
  read -r -t 60 snap <&"$rfd"
  [[ "$snap" =~ ^[0-9A-F-]+$ ]] || { echo "스냅샷 내보내기 실패: $snap" >&2; return 1; }

  printf '%s\n' "$COUNT_SQL" "SELECT '__end__';" >&"$wfd"
  : > "$dir/counts.tsv"
  while read -r -t 300 line <&"$rfd"; do
    [ "$line" = "__end__" ] && break
    printf '%s\n' "$line" >> "$dir/counts.tsv"
  done
  [ "$line" = "__end__" ] || { echo "행 수 조회 실패" >&2; return 1; }
  [ -s "$dir/counts.tsv" ] || { echo "테이블이 없다" >&2; return 1; }

  docker exec -e SNAP="$snap" "$CONTAINER" sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc --snapshot="$SNAP"' > "$dir/db.dump"
  printf '%s\n' "COMMIT;" >&"$wfd"
  exec {wfd}>&-
  wait "$pid"

  local size ts
  size=$(stat -c %s "$dir/db.dump")
  [ "$size" -gt 1024 ] || { echo "덤프가 비정상적으로 작다: $size bytes" >&2; return 1; }

  ts=$(date -u +%Y%m%dT%H%M%SZ)
  aws s3 cp --region "$REGION" --only-show-errors "$dir/counts.tsv" "s3://$BUCKET/db/$ts.counts.tsv"
  aws s3 cp --region "$REGION" --only-show-errors "$dir/db.dump" "s3://$BUCKET/db/$ts.dump"
  echo "uploaded db/$ts.dump ($size bytes, $(wc -l < "$dir/counts.tsv") tables)"
}

if [ "${1:-}" = "--once" ]; then
  once
  exit
fi

# 한 번의 시도는 별도 프로세스로 돌린다. if 조건 안에서는 set -e가 꺼져 중간 실패를 놓치기 때문이다
for attempt in $(seq 0 "$RETRIES"); do
  if "$0" --once; then exit 0; fi
  echo "백업 실패(시도 $((attempt + 1))/$((RETRIES + 1)))" >&2
  [ "$attempt" -lt "$RETRIES" ] && sleep "$RETRY_WAIT"
done
exit 1
