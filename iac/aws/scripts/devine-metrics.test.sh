#!/bin/bash
# devine-metrics.sh 시험(운영과 같은 Ubuntu 22.04): 지표 계산, 스왑 증가분, 컨테이너 상태, 중복 실행, IMDS·전송 실패
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

docker run --rm -i -v "$here:/s:ro" ubuntu:22.04 bash -s <<'EOF'
set -euo pipefail
mkdir -p /bin2 /fp /st /out
cat > /bin2/curl <<'SH'
#!/bin/bash
# 가짜 curl: IMDS 주소면 고정 값, 그 밖(CloudWatch)이면 인자와 본문을 남긴다
for a in "$@"; do case $a in http*) url=$a ;; esac; done
case $url in
  */api/token) [ -n "${IMDS_FAIL:-}" ] && exit 7; echo tok ;;
  */security-credentials/) echo devine-role ;;
  */security-credentials/devine-role) printf '{\n  "AccessKeyId" : "AKIAX",\n  "SecretAccessKey" : "sec",\n  "Token" : "tkn"\n}\n' ;;
  *) printf '%s\n' "$@" > /out/args; while [ $# -gt 0 ]; do [ "$1" = --data ] && printf '%s' "$2" > /out/body; shift; done
     [ -n "${PUT_FAIL:-}" ] && exit 22; exit 0 ;;
esac
SH
cat > /bin2/docker <<'SH'
#!/bin/bash
# DOCKER_STATES="api=unhealthy ai=missing"처럼 주면 그 상태, 없으면 healthy
name=${@: -1}; svc=${name#devine-}
for kv in ${DOCKER_STATES:-}; do [ "${kv%%=*}" = "$svc" ] && { [ "${kv#*=}" = missing ] && exit 1; echo "${kv#*=}"; exit 0; }; done
echo healthy
SH
chmod +x /bin2/*
export PATH=/bin2:$PATH PROC=/fp STATE=/st
mem() { printf 'MemTotal: 934912 kB\nMemAvailable: %s kB\nSwapTotal: 2097148 kB\nSwapFree: %s kB\n' "$1" "$2" > /fp/meminfo; }
vms() { printf 'pgfault 1\npswpin %s\npswpout %s\n' "$1" "$2" > /fp/vmstat; }
fail() { echo "FAIL: $*"; exit 1; }
val() { tr '&' '\n' < /out/body | awk -F= -v m="$1" '$2 == m { split($1, a, "."); i = a[3] } $1 == "MetricData.member." i ".Value" && i { print $2 }'; }
run() { rm -f /out/body /out/args; bash /s/devine-metrics.sh; }

mem 204800 1048574; vms 1000 500
run
[ "$(val MemAvailableMB)" = 200 ] || fail "MemAvailableMB $(val MemAvailableMB)"
[ "$(val SwapUsedPercent)" = 50 ] || fail "SwapUsedPercent $(val SwapUsedPercent)"
[[ $(val DiskUsedPercent) =~ ^[0-9]+$ ]] || fail "DiskUsedPercent $(val DiskUsedPercent)"
[ -z "$(val SwapInPages)" ] || fail "첫 실행인데 스왑 증가분을 보냈다"
[ "$(val UnhealthyContainers)" = 0 ] || fail "모두 healthy인데 $(val UnhealthyContainers)"
grep -q 'Namespace=Devine%2FProd' /out/body || fail "네임스페이스"
grep -q 'Dimensions.member.1.Value=svc' /out/body || fail "Host=svc 차원"
grep -qx 'aws:amz:ap-northeast-2:monitoring' /out/args || fail "SigV4 서명 인자"
grep -qx 'AKIAX:sec' /out/args || fail "IMDS 자격증명"
grep -qx 'X-Amz-Security-Token: tkn' /out/args || fail "세션 토큰 헤더"

vms 1300 650; run
[ "$(val SwapInPages)" = 300 ] && [ "$(val SwapOutPages)" = 150 ] || fail "스왑 증가분 $(val SwapInPages)/$(val SwapOutPages)"

vms 10 5; run
[ -z "$(val SwapInPages)" ] || fail "누적값이 줄었는데(재부팅) 증가분을 보냈다"
vms 40 5; run
[ "$(val SwapInPages)" = 30 ] || fail "재부팅 다음 회차 증가분 $(val SwapInPages)"

DOCKER_STATES="api=unhealthy ai=missing realtime=starting nginx=running" run
[ "$(val UnhealthyContainers)" = 2 ] || fail "unhealthy·missing 2개인데 $(val UnhealthyContainers)"
DOCKER_STATES="nginx=exited" run
[ "$(val UnhealthyContainers)" = 1 ] || fail "멈춘 nginx를 세지 않았다"

exec 8> /st/lock; flock 8
rm -f /out/body; bash /s/devine-metrics.sh 2> /dev/null || fail "중복 실행이면 조용히 끝나야 한다"
[ ! -e /out/body ] || fail "중복 실행인데 전송했다"
exec 8>&-

if IMDS_FAIL=1 run 2> /dev/null; then fail "IMDS 실패인데 성공으로 끝났다"; fi
[ ! -e /out/body ] || fail "자격증명 없이 전송했다"
if PUT_FAIL=1 run 2> /dev/null; then fail "전송 실패인데 성공으로 끝났다"; fi
echo PASS
EOF
