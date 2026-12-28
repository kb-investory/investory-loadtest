#!/usr/bin/env bash
# loadtest/terraform apply 이후, 순서대로 DB 마이그레이션 + 시딩 -> mock_broker -> backend
# -> simulation-api를 배포한다. 순서가 중요 — backend는 mock_broker URL을, simulation-api는
# backend의 JWKS 엔드포인트를 필요로 한다.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "########## [1/4] DB 마이그레이션 + 시딩 ##########"
"$DIR/migrate-db.sh"

echo "########## [2/4] mock_broker 배포 ##########"
"$DIR/deploy-mock-broker.sh"

echo "########## [3/4] backend 배포 ##########"
"$DIR/deploy-backend.sh"

echo "########## [4/4] simulation-api 배포 ##########"
"$DIR/deploy-simulation-api.sh"

source "$DIR/env.sh"
cat <<EOF

########## 완료 ##########
backend         : http://${MAIN_API_IP}:8080
simulation-api  : http://${SIM_API_IP}:8000
mock_broker     : http://${MOCK_BROKER_IP}

다음 단계:
  1) (선택) 모니터링: ./deploy-observability.sh 로 Grafana/InfluxDB, ./tunnel.sh 로 브라우저 접속
  2) ./provision.sh          (USER_COUNT=200 처럼 조정 가능)
  3) ./run-k6.sh broker-sync.js
     ./run-k6.sh tendency-analysis.js
  4) 로그/자원 확인: ./logs.sh backend hikari, watch -n5 ./stats.sh
  5) 끝나면: (cd ../terraform && terraform destroy)
EOF
