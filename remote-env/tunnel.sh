#!/usr/bin/env bash
# loadtest-k6-runner의 Grafana(3000)/InfluxDB(8086)를 로컬 포트로 IAP 터널링한다.
# 이 스크립트는 포그라운드로 열려있어야 하므로 전용 터미널 탭에서 실행해두고,
# 그동안 http://localhost:3000 (Grafana)으로 접속한다. Ctrl+C로 종료.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

echo "터널 여는 중... (Ctrl+C로 종료)"
echo "  Grafana : http://localhost:3000"
echo "  InfluxDB: http://localhost:8086"
gcloud compute ssh loadtest-k6-runner \
  --project="$PROJECT" --zone="$ZONE_APP" --tunnel-through-iap \
  -- -N -L 3000:localhost:3000 -L 8086:localhost:8086
