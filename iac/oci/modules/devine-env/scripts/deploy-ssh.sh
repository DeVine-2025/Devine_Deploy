#!/bin/bash
# deployer SSH 키의 고정 명령(authorized_keys command=). 이 형식 말고는 아무것도 실행하지 않는다
set -euo pipefail
read -r -a a <<< "${SSH_ORIGINAL_COMMAND:-}"
case "${a[0]:-}" in
  deploy) [[ ${#a[@]} -eq 3 && ${a[1]} =~ ^(api|realtime|ai)$ && ${a[2]} =~ ^(qa-)?[0-9a-f]{40}$ ]] ;;
  status) [[ ${#a[@]} -eq 1 ]] ;;
  *) false ;;
esac || { echo "허용하지 않는 명령" >&2; exit 2; }
exec sudo -n /opt/devine/bin/deploy.sh "${a[@]}"
