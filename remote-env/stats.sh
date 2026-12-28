#!/usr/bin/env bash
# 세 VM의 docker stats(CPU/메모리)를 한 번씩 찍어서 나란히 보여준다. 부하 도중 반복 실행하면
# 로컬 `docker stats`처럼 쓸 수 있다 (watch -n 5 ./stats.sh 추천).
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

echo "=== backend (loadtest-api-main-server) ==="
remote_exec loadtest-api-main-server "$ZONE_APP" "sudo docker stats --no-stream backend" || true
echo
echo "=== simulation-api (loadtest-api-simulation-server) ==="
remote_exec loadtest-api-simulation-server "$ZONE_APP" "sudo docker stats --no-stream simulation-api" || true
echo
echo "=== mock-broker (loadtest-mock-server) ==="
remote_exec loadtest-mock-server "$ZONE_MOCK" "sudo docker stats --no-stream mock-broker" || true
