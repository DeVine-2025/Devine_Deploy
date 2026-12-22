#!/bin/bash
# deploy-ssh.sh 입력 검사 시험. sudo를 가짜로 바꿔 넘겨지는 인자만 본다
set -u
here=$(cd "$(dirname "$0")" && pwd)
stub=$(mktemp -d)
trap 'rm -rf "$stub"' EXIT
printf '#!/bin/bash\necho "$*"\n' > "$stub/sudo"
chmod +x "$stub/sudo"
h=0000000000000000000000000000000000000000
fail=0
check() {
  local out
  out=$(PATH="$stub:$PATH" SSH_ORIGINAL_COMMAND="$1" bash "$here/deploy-ssh.sh" 2>/dev/null)
  if [ "$out" != "$2" ]; then echo "FAIL [$1]: '$out' != '$2'"; fail=1; fi
}
check "deploy api qa-$h" "-n /opt/devine/bin/deploy.sh deploy api qa-$h"
check "deploy ai $h" "-n /opt/devine/bin/deploy.sh deploy ai $h"
check "status" "-n /opt/devine/bin/deploy.sh status"
for bad in "deploy api qa-$h; id" "deploy api qa-\$(id)" "deploy db qa-$h" "deploy api qa-$h x" \
  "status x" "bash" "" "deploy api qa-${h}0" "deploy api ../qa-$h"; do
  check "$bad" ""
done
[ $fail -eq 0 ] && echo "deploy-ssh.sh OK"
exit $fail
