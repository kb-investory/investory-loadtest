#!/usr/bin/env bash
# backend를 loadtest-api-main-server에 배포한다. backend/.env(JWT 키, OAuth 시크릿 등 실제 값)는
# 그대로 VM에 올리되, DB/mock_broker/LLM 관련 키만 docker run -e로 덮어쓴다 — local-env/run-backend.sh와
# 동일한 원칙(--env-file로 원본은 읽되 -e가 우선 적용).
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

IMAGE="ghcr.io/kb-investory/investory-backend:latest"
LLM_ENABLED="${LLM_ENABLED:-false}"

if [ ! -f "$BASE/backend/.env" ]; then
  echo "backend/.env가 없습니다 (JWT 키 등 필요)." >&2
  exit 1
fi

echo "[1/4] backend/.env + HikariCP 디버그 logback을 loadtest-api-main-server로 전송..."
remote_copy "$BASE/backend/.env" loadtest-api-main-server "$ZONE_APP" "~/backend.env"
remote_copy "$BASE/loadtest/local-env/hikari-debug-logback.xml" loadtest-api-main-server "$ZONE_APP" "~/hikari-debug-logback.xml"

echo "[2/4] GHCR 로그인 + 이미지 pull..."
remote_exec loadtest-api-main-server "$ZONE_APP" "
  echo '$GHCR_TOKEN' | sudo docker login ghcr.io -u '$GHCR_USER' --password-stdin
  sudo docker pull $IMAGE
"

echo "[3/4] 컨테이너 기동 (LLM_ENABLED=$LLM_ENABLED, mock_broker=$MOCK_BROKER_IP, DB=$DB_HOST)..."
remote_exec loadtest-api-main-server "$ZONE_APP" "
  sudo docker rm -f backend >/dev/null 2>&1 || true
  sudo docker run -d --name backend --restart unless-stopped \
    --env-file ~/backend.env \
    -e MYSQL_HOST='$DB_HOST' \
    -e MYSQL_PORT=3306 \
    -e MYSQL_DB='$DB_NAME' \
    -e MYSQL_USER='$DB_USER' \
    -e MYSQL_PASSWORD='$DB_PASSWORD' \
    -e BROKER_MOCK_SERVER_URL='http://${MOCK_BROKER_IP}' \
    -e LLM_ENABLED='$LLM_ENABLED' \
    -e CATALINA_OPTS='-Dlogback.configurationFile=/loadtest/hikari-debug-logback.xml' \
    -v ~/hikari-debug-logback.xml:/loadtest/hikari-debug-logback.xml:ro \
    -p 8080:8080 \
    $IMAGE
"

echo "[4/4] /health 준비 대기..."
remote_exec loadtest-api-main-server "$ZONE_APP" "
  for i in \$(seq 1 30); do
    if curl -sf -o /dev/null http://localhost:8080/health; then
      echo \"Healthy after \${i} attempt(s)\"; exit 0
    fi
    sleep 2
  done
  echo 'backend가 제시간에 healthy 상태가 되지 않았습니다.' >&2
  sudo docker logs --tail=100 backend
  exit 1
"

echo "완료. backend: http://${MAIN_API_IP}:8080 (VPC 내부에서만 접근 가능)"
