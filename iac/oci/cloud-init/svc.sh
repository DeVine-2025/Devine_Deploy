#!/bin/bash
set -euo pipefail

# ──────────────────────────────────────
# DeVine QA - 서비스 인스턴스 초기화 (ARM64)
# Nginx + API + Realtime + AI
# TLS는 OCI LB가 종료한다. 인증서 자동 갱신은 부팅 뒤 scripts/setup-cert-automation.sh로 따로 구성한다.
# ──────────────────────────────────────

export DEBIAN_FRONTEND=noninteractive

REPO_URL="https://github.com/DeVine-2025/Devine_Deploy"
DEPLOY_DIR="/home/ubuntu/Devine_Deploy"
SERVICE_DIR="${DEPLOY_DIR}/service"

# 시스템 업데이트
apt-get update -y
apt-get upgrade -y
apt-get install -y ca-certificates curl gnupg git jq unzip

# Docker 설치
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg

echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
  https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  > /etc/apt/sources.list.d/docker.list

apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

usermod -aG docker ubuntu
systemctl enable docker
systemctl start docker

# AWS CLI v2 (CD가 S3에서 .env를 받는다)
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-aarch64.zip" -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp
/tmp/aws/install
rm -rf /tmp/aws /tmp/awscliv2.zip

# 레포 클론 + compose가 마운트하는 디렉토리
git clone "${REPO_URL}" "${DEPLOY_DIR}"
mkdir -p "${SERVICE_DIR}/logs/"{api,realtime,ai}
mkdir -p "${SERVICE_DIR}/nginx/"{ssl,log}
chmod -R 777 "${SERVICE_DIR}/logs"
chown -R ubuntu:ubuntu "${DEPLOY_DIR}"

echo "=== DeVine QA SVC setup complete. ubuntu의 ~/.aws 자격증명을 넣은 뒤 CD로 배포한다. ==="
