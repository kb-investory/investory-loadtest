#!/usr/bin/env bash
# 원격 VM의 컨테이너 로그를 tail한다. local-env의 `docker logs -f`와 동일한 역할.
#
# 사용:
#   ./logs.sh backend
#   ./logs.sh mock-broker
#   ./logs.sh simulation-api
#   ./logs.sh backend hikari   # backend 로그를 hikari로 필터링
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

SERVICE="${1:?사용법: ./logs.sh <backend|mock-broker|simulation-api> [grep 필터]}"
FILTER="${2:-}"

case "$SERVICE" in
  backend)         INSTANCE=loadtest-api-main-server;        ZONE="$ZONE_APP"  ;;
  mock-broker)     INSTANCE=loadtest-mock-server;             ZONE="$ZONE_MOCK" ;;
  simulation-api)  INSTANCE=loadtest-api-simulation-server;   ZONE="$ZONE_APP"  ;;
  *) echo "알 수 없는 서비스: $SERVICE (backend|mock-broker|simulation-api)" >&2; exit 1 ;;
esac

CONTAINER="$SERVICE"
[ "$SERVICE" = "mock-broker" ] && CONTAINER="mock-broker"

if [ -n "$FILTER" ]; then
  remote_exec "$INSTANCE" "$ZONE" "sudo docker logs -f $CONTAINER 2>&1 | grep -i --line-buffered '$FILTER'"
else
  remote_exec "$INSTANCE" "$ZONE" "sudo docker logs -f $CONTAINER"
fi
