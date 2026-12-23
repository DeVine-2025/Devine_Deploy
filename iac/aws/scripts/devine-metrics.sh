#!/bin/bash
# cron이 5분마다 부른다. 서버 지표를 CloudWatch(Devine/Prod, Host=svc)로 보낸다
# 상주 프로세스 없이 curl만 쓴다(CloudWatch 에이전트는 1GB 서버에서 메모리 82~155MB). 메모리 지표는 생존 신호를 겸한다(15분 넘게 없으면 알람)
set -euo pipefail
PROC=${PROC:-/proc}
STATE=${STATE:-/var/lib/devine/metrics}
REGION=${REGION:-ap-northeast-2}
IMDS=${IMDS:-http://169.254.169.254}
ENDPOINT=${ENDPOINT:-https://monitoring.$REGION.amazonaws.com/}
HOST_DIM=${HOST_DIM:-svc}
SERVICES=${SERVICES:-nginx api realtime ai}

exec 9> "$STATE/lock"
flock -n 9 || { echo "이전 실행이 아직 돈다. 이번 회차는 건너뛴다" >&2; exit 0; }

kb() { awk -v k="$1:" '$1 == k { print $2 }' "$PROC/meminfo"; }
vm() { awk -v k="$1" '$1 == k { print $2 }' "$PROC/vmstat"; }

body="Action=PutMetricData&Version=2010-08-01&Namespace=Devine%2FProd"
n=0
add() {
  n=$((n + 1))
  body+="&MetricData.member.$n.MetricName=$1&MetricData.member.$n.Value=$2&MetricData.member.$n.Unit=$3"
  body+="&MetricData.member.$n.Dimensions.member.1.Name=Host&MetricData.member.$n.Dimensions.member.1.Value=$HOST_DIM"
}

add MemAvailableMB $(($(kb MemAvailable) / 1024)) Megabytes
swap_total=$(kb SwapTotal) swap_free=$(kb SwapFree)
add SwapUsedPercent $((swap_total > 0 ? (swap_total - swap_free) * 100 / swap_total : 0)) Percent
add DiskUsedPercent "$(df -P / | awk 'NR == 2 { sub("%", "", $5); print $5 }')" Percent

# 스왑 사용량은 예전에 밀려난 페이지라 지금 스와핑 중인지 모른다. 누적값(페이지 수)의 직전 회차 대비 증가분을 보낸다
in_now=$(vm pswpin) out_now=$(vm pswpout)
if read -r in_prev out_prev 2> /dev/null < "$STATE/vmstat" && [ "$in_now" -ge "$in_prev" ] && [ "$out_now" -ge "$out_prev" ]; then
  add SwapInPages $((in_now - in_prev)) Count
  add SwapOutPages $((out_now - out_prev)) Count
fi
echo "$in_now $out_now" > "$STATE/vmstat"

bad=0
for s in $SERVICES; do
  st=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "devine-$s" 2> /dev/null || echo missing)
  # starting은 배포 중이라 정상으로 본다. 기동이 계속 실패하면 unhealthy가 된다
  case $st in healthy | starting | running) ;; *) bad=$((bad + 1)) ;; esac
done
add UnhealthyContainers "$bad" Count

tok=$(curl -fsS -m 3 -X PUT "$IMDS/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
role=$(curl -fsS -m 3 -H "X-aws-ec2-metadata-token: $tok" "$IMDS/latest/meta-data/iam/security-credentials/")
creds=$(curl -fsS -m 3 -H "X-aws-ec2-metadata-token: $tok" "$IMDS/latest/meta-data/iam/security-credentials/$role")
cred() { sed -n "s/.*\"$1\" *: *\"\([^\"]*\)\".*/\1/p" <<< "$creds"; }

curl -fsS -m 10 --aws-sigv4 "aws:amz:$REGION:monitoring" --user "$(cred AccessKeyId):$(cred SecretAccessKey)" \
  -H "X-Amz-Security-Token: $(cred Token)" -H "Content-Type: application/x-www-form-urlencoded" \
  --data "$body" "$ENDPOINT" > /dev/null
