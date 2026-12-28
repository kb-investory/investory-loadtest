#!/usr/bin/env bash
# mock_broker를 loadtest-mock-server에 배포한다. mock_broker/.env(공유 GCP DB를 가리키는 실제
# 설정)는 그대로 VM에 올리되, DB_*만 docker run -e로 덮어쓴다 (-e가 --env-file보다 우선 —
# local-env/mock-broker.override.yml과 동일한 원리).
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

IMAGE="ghcr.io/kb-investory/investory-mock-broker:latest"

if [ ! -f "$BASE/mock_broker/.env" ]; then
  echo "mock_broker/.env가 없습니다. 관리자 계정/client secret 등은 로컬 loadtest와 동일하게 필요합니다." >&2
  exit 1
fi

echo "[1/3] mock_broker/.env를 loadtest-mock-server로 전송..."
remote_copy "$BASE/mock_broker/.env" loadtest-mock-server "$ZONE_MOCK" "~/mockbroker.env"

echo "[2/3] GHCR 로그인 + 이미지 pull..."
remote_exec loadtest-mock-server "$ZONE_MOCK" "
  echo '$GHCR_TOKEN' | sudo docker login ghcr.io -u '$GHCR_USER' --password-stdin
  sudo docker pull $IMAGE
"

echo "[3/3] 컨테이너 기동 (DB_*만 Cloud SQL 로드테스트 DB로 오버라이드)..."
remote_exec loadtest-mock-server "$ZONE_MOCK" "
  sudo docker rm -f mock-broker >/dev/null 2>&1 || true
  sudo docker run -d --name mock-broker --restart unless-stopped \
    --env-file ~/mockbroker.env \
    -e DB_HOST='$DB_HOST' \
    -e DB_PORT=3306 \
    -e DB_NAME='$DB_NAME' \
    -e DB_USER='$DB_USER' \
    -e DB_PASSWORD='$DB_PASSWORD' \
    -p 80:8080 \
    $IMAGE
"

echo "완료. mock_broker: http://${MOCK_BROKER_IP} (VPC 내부에서만 접근 가능)"
