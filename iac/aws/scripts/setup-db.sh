#!/bin/bash
set -euo pipefail

# ──────────────────────────────────────
# DeVine Prod - DB 인스턴스 초기화 (Private Subnet)
# PostgreSQL (pgvector) + Valkey
# DB 인스턴스는 CloudFormation 밖에서 만들었으므로 새로 띄울 때 root로 직접 실행한다.
#   sudo PRIVATE_BUCKET_NAME=<버킷> bash setup-db.sh
# ──────────────────────────────────────

export DEBIAN_FRONTEND=noninteractive

PRIVATE_BUCKET="${PRIVATE_BUCKET_NAME}"
REPO_URL="https://github.com/DeVine-2025/Devine_Deploy"
DEPLOY_DIR="/home/ubuntu/Devine_Deploy"
DB_DIR="${DEPLOY_DIR}/db"

# 시스템 업데이트
apt-get update -y && apt-get upgrade -y
apt-get install -y ca-certificates curl gnupg git awscli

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
systemctl enable docker && systemctl start docker

# 레포 클론 (compose 파일은 레포의 db/docker-compose.yml을 쓴다)
git clone "${REPO_URL}" "${DEPLOY_DIR}"

# db/docker-compose.yml이 postgres 데이터를 /mnt/pgdata/postgres에 bind mount한다
mkdir -p /mnt/pgdata/postgres

# S3에서 .env 받기
aws s3 cp "s3://${PRIVATE_BUCKET}/config/db/.env" "${DB_DIR}/.env"
chown -R ubuntu:ubuntu "${DEPLOY_DIR}"

cd "$DB_DIR" && docker compose up -d

echo "=== DeVine Private DB setup complete ==="
