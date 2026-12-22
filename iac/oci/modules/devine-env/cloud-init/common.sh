# shellcheck shell=bash
# ── 공통: svc·db 모두 (header.sh.tftpl 다음에 이어 붙는다) ──
export DEBIAN_FRONTEND=noninteractive
. /etc/devine.conf

if ! swapon --show=NAME --noheadings | grep -qx /swapfile; then
  fallocate -l "${SWAP_GB}G" /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
echo 'vm.swappiness=10' > /etc/sysctl.d/90-devine-swap.conf
sysctl -p /etc/sysctl.d/90-devine-swap.conf

apt-get update -y
apt-get upgrade -y
apt-get install -y ca-certificates curl gnupg jq unattended-upgrades python3-venv

install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
# 보안 자동 업데이트가 Docker를 올려 컨테이너가 재시작되지 않게 고정한다. 올릴 때는 패치 절차대로 unhold
apt-mark hold docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

install -d -m 755 /etc/docker
cat > /etc/docker/daemon.json <<'JSON'
{ "log-driver": "json-file", "log-opts": { "max-size": "10m", "max-file": "3" } }
JSON
systemctl enable docker
systemctl restart docker
usermod -aG docker ubuntu

install -d -m 755 /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=500M\n' > /etc/systemd/journald.conf.d/90-devine.conf
systemctl restart systemd-journald

cat > /etc/apt/apt.conf.d/52devine-unattended <<'APT'
Unattended-Upgrade::Automatic-Reboot "false";
APT

python3 -m venv /opt/oci-cli
/opt/oci-cli/bin/pip install --quiet --upgrade pip
/opt/oci-cli/bin/pip install --quiet oci-cli
ln -sf /opt/oci-cli/bin/oci /usr/local/bin/oci

install -d -m 755 /opt/devine /opt/devine/bin /opt/devine/app
install -d -m 700 /opt/devine/env

cat > /opt/devine/bin/fetch-env.sh <<'SH'
#!/bin/bash
# 사용: fetch-env.sh <secret 이름> <저장 경로>. Vault secret(.env 파일 전체)을 instance principal로 읽어 root 600으로 쓴다
set -euo pipefail
. /etc/devine.conf
name=${1:?secret name}
dest=${2:?dest path}
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
oci secrets secret-bundle get-secret-bundle-by-name --auth instance_principal \
  --vault-id "$VAULT_ID" --secret-name "$name" \
  --query 'data."secret-bundle-content".content' --raw-output | base64 -d > "$tmp"
[ -s "$tmp" ] || { echo "secret $name 이 비어 있다" >&2; exit 1; }
install -m 600 -o root -g root "$tmp" "$dest"
echo "fetched $name -> $dest"
SH
chmod 755 /opt/devine/bin/fetch-env.sh

# 배포 코드: Deploy 레포 main. svc는 배포 때마다 deploy.sh가 main을 다시 받는다(logs·.env는 git 밖)
git -C /opt/devine/app init -q
git -C /opt/devine/app remote add origin https://github.com/DeVine-2025/Devine_Deploy.git
git -C /opt/devine/app fetch -q origin main
git -C /opt/devine/app checkout -q -f --detach FETCH_HEAD

install -m 755 /opt/devine/app/iac/oci/modules/devine-env/scripts/report-disk.sh /opt/devine/bin/
cat > /etc/cron.d/devine-metrics <<'CRON'
PATH=/usr/local/bin:/usr/bin:/bin
*/5 * * * * root /opt/devine/bin/report-disk.sh 2>&1 | logger -t devine-metrics
CRON
