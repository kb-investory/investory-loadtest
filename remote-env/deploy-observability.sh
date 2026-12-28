#!/usr/bin/env bash
# local-env/observability-compose.yml + grafana-provisioning을 그대로 loadtest-k6-runner에
# 올린다 (backend/mock_broker/DB와는 완전히 별개 스택 — local-env와 동일한 원칙).
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

echo "[1/3] observability-compose.yml + grafana-provisioning 전송..."
remote_exec loadtest-k6-runner "$ZONE_APP" "mkdir -p ~/loadtest/local-env"
remote_copy "$BASE/loadtest/local-env/observability-compose.yml" loadtest-k6-runner "$ZONE_APP" "~/loadtest/local-env/observability-compose.yml"
gcloud compute scp --recurse "$BASE/loadtest/local-env/grafana-provisioning" \
  "loadtest-k6-runner:~/loadtest/local-env/" \
  --project="$PROJECT" --zone="$ZONE_APP" --tunnel-through-iap

echo "[2/3] Docker Compose로 InfluxDB + Grafana 기동..."
remote_exec loadtest-k6-runner "$ZONE_APP" "
  cd ~/loadtest/local-env
  sudo docker compose -f observability-compose.yml up -d
"

echo "[3/3] 완료."
cat <<EOF

Grafana/InfluxDB가 loadtest-k6-runner 안에서만(외부IP 없음) 떠 있습니다.
브라우저로 보려면 별도 터미널에서 터널을 열어두세요:

  ./tunnel.sh

그리고 http://localhost:3000 접속 (익명/Admin, 인증 없음 — VM이 IAP 뒤에 있어 로컬 전용과 동일 신뢰 수준).
EOF
