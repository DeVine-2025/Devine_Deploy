#!/bin/bash
# 주간 복원 검증 임시 인스턴스의 user data: 최신 덤프를 복원해 덤프와 같은 시점의 행 수(backup-db.sh가 함께 올림)와 대조하고,
# 결과를 restore-check/{ok,fail}/<RunId>.json에 남긴 뒤 스스로 종료한다(종료 시 삭제). 바깥 통신은 IPv6 + S3 게이트웨이 엔드포인트뿐이다
set -uo pipefail
exec > /var/log/restore-check.log 2>&1
shutdown -h +40

BUCKET=devine-prod-db-backup
REGION=ap-northeast-2
COUNT_SQL="SELECT table_name, (xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text FROM information_schema.tables WHERE table_schema = 'public' AND table_type = 'BASE TABLE' ORDER BY 1;"

start=$(date +%s)
status=fail
reason=start
dump=""
tables=0
mismatches=0

token=$(curl -sf -X PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 3600")
run_id=$(curl -sf -H "X-aws-ec2-metadata-token: $token" http://169.254.169.254/latest/meta-data/tags/instance/RunId || echo "manual-$(date -u +%Y%m%dT%H%M%SZ)")

# Ubuntu 24.04에는 awscli 패키지가 없어 공식 이미지를 쓴다. IMDS 홉 제한(1) 때문에 호스트 네트워크로 띄운다
aws() { docker run --rm --network host -v /work:/work -e AWS_DEFAULT_REGION="$REGION" amazon/aws-cli "$@"; }

finish() {
  printf '{"run_id":"%s","status":"%s","reason":"%s","dump":"%s","tables":%d,"mismatches":%d,"seconds":%d}\n' \
    "$run_id" "$status" "$reason" "$dump" "$tables" "$mismatches" "$(($(date +%s) - start))" > /work/result.json
  aws s3 cp --only-show-errors /work/result.json "s3://$BUCKET/restore-check/$status/$run_id.json"
  shutdown -h now
}
mkdir -p /work
trap finish EXIT
set -e

reason=install
# EC2 지역 미러는 IPv6 주소가 없다
sed -i 's#http://[a-z0-9.-]*\.ec2\.ports\.ubuntu\.com#http://ports.ubuntu.com#g' /etc/apt/sources.list.d/ubuntu.sources
apt-get update -q
DEBIAN_FRONTEND=noninteractive apt-get install -y -q docker.io

reason=download
dump=$(aws s3api list-objects-v2 --bucket "$BUCKET" --prefix db/ --query "Contents[?ends_with(Key, '.dump')].Key" --output text | tr '\t' '\n' | sort | tail -1)
[ -n "$dump" ]
[ "$dump" != None ]
aws s3 cp --only-show-errors "s3://$BUCKET/$dump" /work/db.dump
aws s3 cp --only-show-errors "s3://$BUCKET/${dump%.dump}.counts.tsv" /work/expected.tsv

reason=postgres
docker run -d --name pg -e POSTGRES_PASSWORD=restore -e POSTGRES_DB=restore -v /work:/work pgvector/pgvector:pg17 > /dev/null
# 초기화 중 임시 서버는 TCP를 열지 않아, TCP로 붙으면 본 서버가 뜬 것이다
for _ in $(seq 90); do docker exec pg psql -U postgres -h 127.0.0.1 -d restore -qAtc 'SELECT 1' > /dev/null 2>&1 && break; sleep 2; done

reason=restore
docker exec pg pg_restore -U postgres -h 127.0.0.1 -d restore --no-owner --no-privileges /work/db.dump

reason=compare
docker exec pg psql -U postgres -h 127.0.0.1 -d restore -qAtX -v ON_ERROR_STOP=1 -c "$COUNT_SQL" > /work/actual.tsv
tables=$(wc -l < /work/expected.tsv)
mismatches=$(diff /work/expected.tsv /work/actual.tsv | grep -c '^[<>]' || true)
[ "$tables" -gt 0 ]
[ "$mismatches" -eq 0 ]

status=ok
reason=ok
