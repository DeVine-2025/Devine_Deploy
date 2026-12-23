#!/bin/bash
# backup-check.yml의 인증서 단계를 YAML에서 꺼내 실제 api.devine.kr과 가짜 aws로 실행한다(정상, 알림 경로, 접속 실패)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
wf="$here/../../../.github/workflows/backup-check.yml"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
ruby -ryaml -e '
  step = YAML.load_file(ARGV[0])["jobs"]["check"]["steps"].find { |s| s["name"].to_s.include?("인증서") } or abort "인증서 단계 없음"
  File.write(ARGV[1], step["run"])' "$wf" "$t/cert.sh"

run() { # $1=MIN_DAYS, $2=hosts 덮어쓰기(없으면 실제 DNS)
  docker run --rm -v "$t:/t:ro" ${2:+--add-host "$2"} ubuntu:22.04 bash -c '
    apt-get update -qq > /dev/null && apt-get install -y -qq openssl ca-certificates > /dev/null 2>&1
    mkdir /b && printf "#!/bin/sh\necho \"\$@\" > /tmp/published\n" > /b/aws && chmod +x /b/aws
    export PATH=/b:$PATH TOPIC_ARN=arn:x MIN_DAYS='"$1"' GITHUB_SERVER_URL=s GITHUB_REPOSITORY=r GITHUB_RUN_ID=1
    bash --noprofile --norc -eo pipefail /t/cert.sh; rc=$?
    echo "rc=$rc published=$([ -e /tmp/published ] && echo yes || echo no)"'
}
fail() { echo "FAIL: $*"; exit 1; }

out=$(run 14); echo "$out" | tail -2
echo "$out" | grep -q "rc=0 published=no" || fail "인증서가 넉넉한데 알렸다"
out=$(run 400); echo "$out" | tail -1
echo "$out" | grep -q "rc=1 published=yes" || fail "기준 400일인데 알리지 않았다"
out=$(run 14 api.devine.kr:127.0.0.1); echo "$out" | tail -2
echo "$out" | grep -q "days_left=-1" || fail "접속 실패인데 남은 일수를 계산했다"
echo "$out" | grep -q "rc=1 published=yes" || fail "접속 실패인데 알리지 않았다"
echo PASS
