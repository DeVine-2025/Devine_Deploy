#!/bin/bash
# 매일 DB를 pg_dump(custom 형식)로 받아 백업 버킷에 올린다. 8일 지난 덤프는 버킷 수명 주기 규칙이 지운다. 실패하면 알림 주제로 보낸다
set -euo pipefail
. /etc/devine.conf
export OCI_CLI_AUTH=instance_principal

tmp=$(mktemp /var/tmp/devine-db-XXXXXX.dump)
alert() {
  oci ons message publish --topic-id "$ALERT_TOPIC_ID" --title "[devine-$ENV] DB 백업 실패" \
    --body "$(hostname) $(date -Is): $1. journalctl -t devine-backup 확인" > /dev/null || true
}
cleanup() {
  local rc=$?
  rm -f "$tmp"
  [ "$rc" -eq 0 ] || alert "종료 코드 $rc"
}
trap cleanup EXIT

docker exec devine-postgres sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$tmp"
size=$(stat -c %s "$tmp")
[ "$size" -gt 1024 ] || { echo "덤프가 비정상적으로 작다: $size bytes" >&2; exit 1; }

name="db/$(date -u +%Y%m%dT%H%M%SZ).dump"
oci os object put --bucket-name "devine-$ENV-backup" --name "$name" --file "$tmp" --no-overwrite > /dev/null
echo "uploaded $name ($size bytes)"
