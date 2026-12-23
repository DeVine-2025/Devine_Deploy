#!/bin/bash
# deploy-aws.yml의 셸 단계(역할 secret 확인, SSM 실행·대기)를 가짜 aws로 실행한다. 운영 실행 전에 실패 경로를 확인하기 위함
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
wf="$here/../../../.github/workflows/deploy-aws.yml"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

ruby -ryaml -e '
  steps = YAML.load_file(ARGV[0])["jobs"]["deploy"]["steps"]
  { "Check role secret" => "role.sh", "Deploy via SSM" => "ssm.sh" }.each do |name, out|
    step = steps.find { |s| s["name"] == name } or abort "단계 없음: #{name}"
    File.write(File.join(ARGV[1], out), step["run"])
  end' "$wf" "$t"

mkdir "$t/bin"
cat > "$t/bin/aws" <<'SH'
#!/bin/bash
# MODE: ok | flaky(조회 2번 실패 후 성공) | deny(조회가 계속 실패) | failed(명령 실패)
case "$*" in
  *send-command*) echo cmd-1 ;;
  *--details*) echo "== 배포 로그" ;;
  *list-command-invocations*)
    n=$(($(cat "$CALLS" 2> /dev/null || echo 0) + 1)); echo $n > "$CALLS"
    case $MODE in
      deny) echo "AccessDeniedException" >&2; exit 254 ;;
      flaky) [ $n -le 2 ] && { echo "Could not connect" >&2; exit 255; }; echo Success ;;
      failed) echo Failed ;;
      ok) [ $n -le 2 ] && echo InProgress || echo Success ;;
    esac ;;
esac
SH
printf '#!/bin/sh\nexit 0\n' > "$t/bin/sleep"
chmod +x "$t/bin/aws" "$t/bin/sleep"

fail() { echo "FAIL: $*"; exit 1; }
# GitHub 기본 셸과 같은 옵션
run() { PATH="$t/bin:$PATH" CALLS="$t/calls" SERVICE=api IMAGE_TAG=x GITHUB_RUN_ID=1 bash --noprofile --norc -eo pipefail "$t/$1" > "$t/out" 2>&1; }

ROLE="" run role.sh && fail "빈 역할 secret인데 통과"
grep -q "AWS_DEPLOY_ROLE_ARN이 비었다" "$t/out" || fail "빈 역할 secret 안내 없음"
ROLE=arn:x run role.sh || fail "역할 secret이 있는데 실패"

for m in ok flaky; do
  rm -f "$t/calls"; MODE=$m run ssm.sh || { cat "$t/out"; fail "$m: 성공해야 한다"; }
  grep -q "status=Success" "$t/out" || fail "$m: status=Success 없음"
done

rm -f "$t/calls"; MODE=failed run ssm.sh && fail "failed: 실패해야 한다"
grep -q "status=Failed" "$t/out" || fail "failed: status=Failed 없음"

rm -f "$t/calls"; MODE=deny run ssm.sh && fail "deny: 실패해야 한다"
[ "$(cat "$t/calls")" -le 5 ] || fail "deny: 조회가 계속 실패하는데 $(cat "$t/calls")번 재시도"
grep -q "연속 실패" "$t/out" || fail "deny: 원인 안내 없음"
echo PASS
