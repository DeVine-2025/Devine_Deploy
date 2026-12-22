# shellcheck shell=bash
# ── db: Postgres + Valkey. 데이터는 블록 볼륨(/data)에만 둔다 ──
# 볼륨 연결은 인스턴스 생성 뒤에 붙으므로 부팅 직후엔 아직 없을 수 있다
root_disk=$(lsblk -no PKNAME "$(findmnt -no SOURCE /)")
dev=""
for _ in $(seq 1 120); do
  dev=$(lsblk -dn -o NAME,TYPE | awk -v r="$root_disk" '$2=="disk" && $1!=r {print "/dev/"$1; exit}')
  [ -n "$dev" ] && break
  sleep 5
done
[ -n "$dev" ] || { echo "데이터 볼륨이 10분 안에 붙지 않았다" >&2; exit 1; }

fresh=0
if ! blkid "$dev" >/dev/null 2>&1; then
  mkfs.ext4 -L devine-data "$dev"
  fresh=1
fi
uuid=$(blkid -s UUID -o value "$dev")
install -d -m 755 /data
grep -q "UUID=$uuid" /etc/fstab || echo "UUID=$uuid /data ext4 defaults,nofail 0 2" >> /etc/fstab
mountpoint -q /data || mount /data

if [ "$fresh" = 1 ]; then
  touch /data/.devine-db-volume
  install -d /data/postgres /data/valkey
fi
# 표식이 없으면 다른 디스크를 잘못 잡은 것이므로 DB를 띄우지 않는다
[ -f /data/.devine-db-volume ] || { echo "/data에 .devine-db-volume 표식이 없다" >&2; exit 1; }

install -d -m 755 /etc/systemd/system/docker.service.d
printf '[Unit]\nRequiresMountsFor=/data\n' > /etc/systemd/system/docker.service.d/10-devine-data.conf
systemctl daemon-reload
systemctl restart docker

echo "=== db 초기화 끝 ($ENV) ==="

# 매일 03:30 KST DB 덤프를 백업 버킷으로
install -m 755 /opt/devine/app/iac/oci/modules/devine-env/scripts/backup-db.sh /opt/devine/bin/
cat > /etc/cron.d/devine-backup <<'CRON'
PATH=/usr/local/bin:/usr/bin:/bin
30 18 * * * root /opt/devine/bin/backup-db.sh 2>&1 | logger -t devine-backup
CRON
