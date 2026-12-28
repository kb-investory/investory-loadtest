#!/usr/bin/env bash
# backend를 로컬 격리 환경(로컬 DB + 로컬 mock_broker)을 향하도록 실행한다.
# backend/.env는 그대로 두고(--env-file로 읽기만 함) 로컬 격리에 필요한 키만 -e로 덮어쓴다.
# -e가 --env-file보다 우선 적용되므로 JWT/OAuth/OpenAI 시크릿 등 나머지는 원본 .env 값 그대로.
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

MYSQL_PASSWORD="${MYSQL_ROOT_PASSWORD:-changeme}"
LLM_ENABLED="${LLM_ENABLED:-false}"  # 시나리오 2 순수 용량 테스트 기본값. LLM 포함 종단 테스트는 true로.
HOST_PORT="${HOST_PORT:-8080}"
SKIP_TESTS="${SKIP_TESTS:-false}"

echo "[1/3] backend WAR 빌드..."
if [ "$SKIP_TESTS" = "true" ]; then
  (cd "$BASE/backend" && ./gradlew clean build -x test)
else
  (cd "$BASE/backend" && ./gradlew clean build)
fi

echo "[2/3] Docker 이미지 빌드..."
docker build -t kbinvestory-backend:loadtest "$BASE/backend"

echo "[3/3] 컨테이너 실행..."
docker rm -f kbinvestory-backend-loadtest >/dev/null 2>&1 || true
docker run -d --name kbinvestory-backend-loadtest \
  --env-file "$BASE/backend/.env" \
  -e MYSQL_HOST=host.docker.internal \
  -e MYSQL_PORT=3306 \
  -e MYSQL_DB=kbinvestory_local \
  -e MYSQL_USER=root \
  -e MYSQL_PASSWORD="$MYSQL_PASSWORD" \
  -e BROKER_MOCK_SERVER_URL=http://host.docker.internal \
  -e LLM_ENABLED="$LLM_ENABLED" \
  -e CATALINA_OPTS="-Dlogback.configurationFile=/loadtest/hikari-debug-logback.xml" \
  -v "$BASE/loadtest/local-env/hikari-debug-logback.xml:/loadtest/hikari-debug-logback.xml:ro" \
  -p "$HOST_PORT:8080" \
  kbinvestory-backend:loadtest

echo "완료. backend: http://localhost:$HOST_PORT (LLM_ENABLED=$LLM_ENABLED)"
echo "로그: docker logs -f kbinvestory-backend-loadtest"
