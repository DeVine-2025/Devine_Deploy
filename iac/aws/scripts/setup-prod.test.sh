#!/bin/bash
# setup-prod.sh 시험: 빈 Ubuntu 22.04 컨테이너에서 apt·Docker 설치부터 nginx https 응답까지 실제로 돌린다(약 3분, 인터넷 필요)
# 가짜: aws, certbot, systemctl, swapon, 앱 이미지. 운영 주소·AWS에는 접속하지 않는다
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../.." && pwd)
docker run -d --rm --privileged --name e2setup --add-host api.devine.kr:127.0.0.1 -v /var/lib/docker ubuntu:22.04 sleep 3600 > /dev/null
# rm -f와 달리 kill은 --rm이 익명 볼륨까지 지운다
trap 'docker kill e2setup > /dev/null' EXIT
docker exec e2setup mkdir /src
# 무시 목록(.env·인증서)에 없는 파일만 넘긴다
git -C "$repo" ls-files -co --exclude-standard -z -- iac/aws/scripts service | tar -C "$repo" --no-xattrs --null -T - -cf - | docker exec -i e2setup tar -C /src -xf -

docker exec -i e2setup bash -s <<'IN'
set -euo pipefail
fail() { echo "FAIL: $*"; exit 1; }
export DEBIAN_FRONTEND=noninteractive
# AMI에는 있고 컨테이너 이미지에는 없는 것
{ apt-get update && apt-get install -y sudo curl ca-certificates git openssl python3; } > /dev/null 2>&1
useradd -m -s /bin/bash ubuntu
mkdir -p /etc/cron.d /ca /params

B=/usr/local/bin
cat > $B/swapon <<'SH'
#!/bin/bash
[ "${1:-}" = --show=NAME ] && { cat /swap.on 2> /dev/null; exit 0; }
echo "$1" >> /swap.on
SH
cat > $B/systemctl <<'SH'
#!/bin/bash
[ "$*" = "enable --now docker" ] || exit 0
docker info > /dev/null 2>&1 && exit 0
# cgroup v2 컨테이너 안의 Docker는 루트 cgroup이 비어 있어야 한다
mkdir -p /sys/fs/cgroup/init
xargs -rn1 < /sys/fs/cgroup/cgroup.procs > /sys/fs/cgroup/init/cgroup.procs 2> /dev/null || true
sed -e 's/ / +/g' -e 's/^/+/' < /sys/fs/cgroup/cgroup.controllers > /sys/fs/cgroup/cgroup.subtree_control || true
nohup dockerd > /var/log/dockerd.log 2>&1 < /dev/null &
for _ in $(seq 60); do docker info > /dev/null 2>&1 && exit 0; sleep 1; done
tail -20 /var/log/dockerd.log; exit 1
SH
cat > $B/aws <<'SH'
#!/bin/bash
for ((i = 1; i <= $#; i++)); do j=$((i + 1)); case ${!i} in --path) path=${!j} ;; --name) name=${!j} ;; --value) value=${!j} ;; esac; done
case $2 in
  get-parameters-by-path) cat "/params/${path##*/}.json" ;;
  get-parameter) cat "/params/${name##*/}.pem" || exit 254; echo ;;
  put-parameter) [ ! -e /deny ] || exit 254; cp "${value#file://}" "/params/${name##*/}.pem" ;;
  *) exit 9 ;;
esac
SH
cat > $B/certbot <<'SH'
#!/bin/bash
docker stop devine-nginx > /dev/null || true
mkdir -p /etc/letsencrypt/live/api.devine.kr && cd /etc/letsencrypt/live/api.devine.kr
cp /ca/new.pem cert.pem; cp /ca/ca.pem chain.pem; cat cert.pem chain.pem > fullchain.pem; cp /ca/new.key privkey.pem
docker start devine-nginx > /dev/null || true
SH
chmod +x $B/{swapon,systemctl,aws,certbot}

cd /ca
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=e2ca -keyout ca.key -out ca.pem 2> /dev/null
for n in old new; do
  openssl req -newkey rsa:2048 -nodes -subj /CN=api.devine.kr -keyout $n.key -out $n.csr 2> /dev/null
  openssl x509 -req -in $n.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 1 -extfile <(echo subjectAltName=DNS:api.devine.kr) -out $n.pem 2> /dev/null
done
cp ca.pem /usr/local/share/ca-certificates/e2.crt && update-ca-certificates > /dev/null 2>&1
cp old.pem /params/cert.pem; cp ca.pem /params/chain.pem; cp old.key /params/privkey.pem
R=localhost:5055/e2test
p() { printf '{"Name":"/x/%s","Value":"%s"}' "$1" "$2"; }
echo "[$(p DOCKER_USERNAME $R),$(p API_PORT 8080),$(p REALTIME_PORT 8081),$(p FAST_PORT 8000)]" > /params/compose.json
for s in common api realtime ai; do echo "[$(p KEY_$s v)]" > /params/$s.json; done

git config --global --add safe.directory '*'
cd /src && git init -q -b main && git add -A && git -c user.email=t@t -c user.name=t commit -qm init
git clone -q --bare /src /origin.git && chown -R ubuntu:ubuntu /origin.git
export REPO_URL=/origin.git
S=/src/iac/aws/scripts/setup-prod.sh
A=$(printf 'a%.0s' {1..40}) C=$(printf 'c%.0s' {1..40})
served() { openssl s_client -connect 127.0.0.1:443 -servername api.devine.kr < /dev/null 2> /dev/null | openssl x509 -noout -serial; }
serial() { openssl x509 -in "$1" -noout -serial; }

bash $S abc def ghi 2> /dev/null && fail "SHA가 아닌 값은 거부"
sudo -u ubuntu bash $S 2> /dev/null && fail "root가 아니면 거부"

bash $S cert > /tmp/o0 2>&1 && fail "준비하지 않은 서버에서 cert가 실행됐다"
grep -q "준비한다" /tmp/o0 || fail "준비 확인이 아닌 이유로 멈췄다"
cp /ca/new.key /params/privkey.pem
bash $S > /tmp/o0 2>&1 && fail "인증서와 키가 짝이 아니면 실패해야 한다"
grep -q "짝이 아니다" /tmp/o0 || { tail -20 /tmp/o0; fail "키 불일치가 아닌 이유로 멈췄다"; }
find /tmp -mindepth 1 -maxdepth 1 -type d -name 'tmp.*' | grep -q . && fail "실패 뒤 개인키 임시 폴더가 남는다"
[ ! -e /etc/cron.d/devine-metrics ] || fail "준비가 중간에 실패했는데 지표 cron이 남는다"
cp /ca/old.key /params/privkey.pem
echo "ok 중간 실패(키 불일치)에서 멈추고 임시 파일 정리"

rm /params/cert.pem
OLD_SERVER_STOPPED=1 bash $S $A $A $C > /tmp/o0 2>&1 && fail "저장된 인증서가 없는데 성공했다"
grep -q "받지 못했다" /tmp/o0 || { tail -5 /tmp/o0; fail "인증서가 아닌 이유로 멈췄다"; }
[ ! -e /etc/cron.d/devine-metrics ] || fail "앱을 띄우기 전에 실패했는데 지표 cron이 남는다"
bash $S cert > /tmp/o0 2>&1 || { tail -5 /tmp/o0; fail "저장된 인증서가 없을 때 새로 발급할 수 없다"; }
cmp -s /params/cert.pem /ca/new.pem || fail "새 인증서가 Parameter Store에 올라가지 않았다"
cp /ca/old.pem /params/cert.pem; cp /ca/old.key /params/privkey.pem
echo "ok 저장된 인증서가 없으면 cert로 먼저 발급"

echo '# e2-new' >> iac/aws/scripts/devine-metrics.sh
git -c user.email=t@t -c user.name=t commit -qam fix && git push -q /origin.git main && chown -R ubuntu:ubuntu /origin.git

bash $S > /tmp/o1 2>&1 || { tail -20 /tmp/o1; fail "준비 실패(재실행)"; }
grep -q e2-new /usr/local/bin/devine-metrics.sh || fail "재실행이 옛 체크아웃의 스크립트를 설치했다"
[ -z "$(docker ps -q)" ] || fail "준비만 했는데 컨테이너가 떴다"
[ ! -e /etc/cron.d/devine-metrics ] || fail "준비만 했는데 지표 cron이 있다"
[ "$(wc -l < /swap.on)" = 1 ] && [ "$(grep -c swapfile /etc/fstab)" = 1 ] || fail "재실행에 스왑이 중복됐다"
[ "$(stat -c %a:%U /home/ubuntu/Devine_Deploy/service/.env)" = 600:ubuntu ] || fail ".env 권한"
[ "$(stat -c %a /home/ubuntu/Devine_Deploy/service/nginx/ssl/live/api.devine.kr/privkey.pem)" = 600 ] || fail "개인키 권한"
echo "ok 재실행으로 준비 완료: 앱·지표 꺼짐, $(docker --version)"

docker run -d --name reg -p 127.0.0.1:5055:5000 registry:2 > /dev/null 2>&1
app() { # 이름 태그 포트 경로
  printf 'FROM busybox\nRUN mkdir -p /w/%s && echo ok > /w/%s/index.html && printf "#!/bin/sh\\nexec wget -q -O- http://localhost:%s/%s/\\n" > /bin/curl && chmod +x /bin/curl\nCMD ["httpd","-f","-p","%s","-h","/w"]\n' "$4" "$4" "$3" "$4" "$3" \
    | docker build -q -t "$R/devine-$1:$2" - > /dev/null
  docker push -q "$R/devine-$1:$2" > /dev/null
}
app api $A 8080 actuator/health; app realtime $A 8081 actuator/health; app ai $C 8000 health

openssl s_server -accept 443 -cert /ca/old.pem -key /ca/old.key -www > /dev/null 2>&1 &
old=$!; sleep 1
OLD_SERVER_STOPPED=1 bash $S $A $A $C > /tmp/o2 2>&1 && fail "옛 서버가 응답하는데 앱을 띄웠다"
grep -q "아직 응답한다" /tmp/o2 || { tail /tmp/o2; fail "옛 서버 확인이 아닌 이유로 멈췄다"; }
kill $old; wait $old 2> /dev/null || true
bash $S $A $A $C > /tmp/o2 2>&1 && fail "옛 서버를 멈췄다는 확인 없이 앱을 띄웠다"
grep -q OLD_SERVER_STOPPED /tmp/o2 || fail "옛 서버 정지 확인이 아닌 이유로 멈췄다"
echo "ok 옛 서버가 응답하거나 정지 확인이 없으면 거부"

export OLD_SERVER_STOPPED=1
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=wrong -keyout /params/privkey.pem -out /params/cert.pem 2> /dev/null
bash $S $A $A $C > /tmp/o2 2>&1 && fail "믿을 수 없는 인증서인데 성공으로 끝났다"
grep -q "https 확인에 실패" /tmp/o2 || { tail /tmp/o2; fail "https 확인이 아닌 이유로 멈췄다"; }
[ -z "$(docker ps -q --filter name=^devine-)" ] || fail "실패 뒤 앱이 켜져 있다"
[ ! -e /etc/cron.d/devine-metrics ] || fail "실패 뒤 지표 cron이 남는다"
bash $S cert > /tmp/o2 2>&1 || { tail -5 /tmp/o2; fail "앱 기동 실패 뒤 cert가 실패했다"; }
[ -z "$(docker ps -q --filter name=^devine-)" ] || fail "앱 기동 실패 뒤 cert가 nginx를 켰다"
cp /ca/old.pem /params/cert.pem; cp /ca/ca.pem /params/chain.pem; cp /ca/old.key /params/privkey.pem

start=$SECONDS
bash $S $A $A $C > /tmp/o3 2>&1 || { tail -40 /tmp/o3; docker ps -a; fail "앱 기동 실패"; }
for s in api realtime ai nginx; do [ "$(docker inspect -f '{{.State.Running}}' devine-$s)" = true ] || fail "$s 가 떠 있지 않다"; done
[ "$(docker inspect -f '{{.HostConfig.LogConfig.Type}}' devine-nginx)" = awslogs ] || fail "nginx가 awslogs가 아니다"
[ -e /etc/cron.d/devine-metrics ] || fail "지표 cron이 없다"
[ "$(served)" = "$(serial /ca/old.pem)" ] || fail "Parameter Store 인증서로 응답하지 않는다"
echo "ok https 확인 실패 뒤 cert를 하고 같은 명령으로 재실행, 앱 3개·nginx 기동, https 200 ($((SECONDS - start))초)"

bash $S > /tmp/o4 2>&1 && fail "운영 중인 서버에서 다시 실행됐다"
grep -q "돌고 있다" /tmp/o4 || fail "운영 중 확인이 아닌 이유로 멈췄다"
docker stop devine-nginx > /dev/null
bash $S > /tmp/o4 2>&1 && fail "nginx만 죽은 운영 서버에서 실행됐다"
grep -q "돌고 있다" /tmp/o4 || fail "운영 중 확인이 아닌 이유로 멈췄다"
docker start devine-nginx > /dev/null
echo "ok 운영 중인 서버에서는 거부"

touch /deny
bash $S cert > /tmp/o5 2>&1 && fail "Parameter Store에 올리지 못했는데 성공으로 끝났다"
sleep 2
[ "$(served)" = "$(serial /ca/new.pem)" ] || fail "올리기에 실패하면 nginx가 새 인증서로 바뀌지 않는다"
grep -q "올리지 못했다" /tmp/o5 || { tail /tmp/o5; fail "올리기 실패가 아닌 이유로 멈췄다"; }
rm /deny
bash $S cert > /tmp/o5 2>&1 || { tail -20 /tmp/o5; fail "cert 실패"; }
cmp -s /params/cert.pem /ca/new.pem && cmp -s /params/privkey.pem /ca/new.key || fail "새 인증서가 Parameter Store에 올라가지 않았다"
echo "ok 새 인증서 발급 뒤 nginx·Parameter Store 반영, 올리기가 실패해도 nginx는 반영(certbot은 가짜)"

kill "$(pidof dockerd)"
for _ in $(seq 60); do pidof dockerd > /dev/null || break; sleep 1; done
bash $S > /tmp/o6 2>&1 && fail "Docker가 꺼진 운영 서버에서 실행됐다"
grep -q "응답하지 않는다" /tmp/o6 || { tail /tmp/o6; fail "Docker 확인이 아닌 이유로 멈췄다"; }
[ -e /etc/cron.d/devine-metrics ] || fail "Docker가 꺼진 운영 서버의 지표 cron을 지웠다"
echo "ok Docker가 꺼진 운영 서버에서는 거부"
echo PASS
IN
