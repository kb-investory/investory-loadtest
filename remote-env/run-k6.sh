#!/usr/bin/env bash
# k6 시나리오를 loadtest-k6-runner 안에서 실행한다 (provision.sh를 먼저 돌려서 fixtures/users.json이
# 그 VM에 이미 있어야 함). Grafana/InfluxDB가 떠 있으면(deploy-observability.sh) 자동으로 지표를
# 흘려보낸다.
#
# 사용:
#   ./run-k6.sh broker-sync.js
#   ./run-k6.sh tendency-analysis.js
#   ./run-k6.sh simulation-scenario.js                     # BASE_URL/BROKER_BASE_URL 자동으로 sim/main IP
#   BASE_URL=... BROKER_BASE_URL=... ./run-k6.sh <scenario> # 필요하면 직접 오버라이드
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

SCENARIO="${1:?사용법: ./run-k6.sh <scenario.js>}"

# simulation-scenario.js는 investory-simulation-api(8000)를 겨냥하고, backend(8080)에도 별도로
# 접속해야 한다(계좌 연동 setup) — 나머지 시나리오는 전부 backend 하나만 본다.
if [ "$SCENARIO" = "simulation-scenario.js" ]; then
  TARGET_BASE_URL="${BASE_URL:-http://${SIM_API_IP}:8000}"
else
  TARGET_BASE_URL="${BASE_URL:-http://${MAIN_API_IP}:8080}"
fi
BROKER_BASE_URL="${BROKER_BASE_URL:-http://${MAIN_API_IP}:8080}"

echo "[1/2] scenarios/ 최신본 동기화..."
gcloud compute scp --recurse "$BASE/loadtest/scenarios" \
  "loadtest-k6-runner:~/loadtest/" --project="$PROJECT" --zone="$ZONE_APP" --tunnel-through-iap

echo "[2/2] k6 실행 (BASE_URL=$TARGET_BASE_URL, BROKER_BASE_URL=$BROKER_BASE_URL)..."
remote_exec loadtest-k6-runner "$ZONE_APP" "
  cd ~/loadtest
  if sudo docker ps --format '{{.Names}}' | grep -q kbinvestory-loadtest-influxdb; then
    k6 run -e BASE_URL='$TARGET_BASE_URL' -e BROKER_BASE_URL='$BROKER_BASE_URL' -o influxdb=http://localhost:8086/k6 scenarios/$SCENARIO
  else
    k6 run -e BASE_URL='$TARGET_BASE_URL' -e BROKER_BASE_URL='$BROKER_BASE_URL' scenarios/$SCENARIO
  fi
"
