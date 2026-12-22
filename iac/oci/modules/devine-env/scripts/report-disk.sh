#!/bin/bash
# 에이전트 지표에 디스크 사용률이 없어 사용자 정의 지표(devine_custom.DiskUtilization)로 보낸다. 5분마다 cron
set -euo pipefail
export OCI_CLI_AUTH=instance_principal

md() { curl -sf -H 'Authorization: Bearer Oracle' "http://169.254.169.254/opc/v2/instance/$1"; }
comp=$(md compartmentId)
name=$(md displayName)
region=$(md canonicalRegionName)
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)

items=""
for mp in / /data; do
  mountpoint -q "$mp" || continue
  pct=$(df --output=pcent "$mp" | tail -1 | tr -dc 0-9)
  items+="${items:+,}{\"namespace\":\"devine_custom\",\"compartmentId\":\"$comp\",\"name\":\"DiskUtilization\",\"dimensions\":{\"resourceDisplayName\":\"$name\",\"mount\":\"$mp\"},\"datapoints\":[{\"timestamp\":\"$now\",\"value\":$pct}]}"
done

oci monitoring metric-data post --endpoint "https://telemetry-ingestion.$region.oraclecloud.com" --metric-data "[$items]" > /dev/null
