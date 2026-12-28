#!/usr/bin/env bash
# simulation-api를 loadtest-api-simulation-server에 배포한다. 이 서비스는 로컬에 .env가 아예
# 없어서(investory-simulation-api/.env.example만 존재) scp할 파일이 없다 — 필요한 값을 전부
# docker run -e로 직접 넘긴다. OPENAI_API_KEY가 없어도 룰 기반 fallback으로 기동은 된다
# (.env.example 주석 참고) — LLM 관련 시나리오를 테스트할 게 아니면 안 넘겨도 무방.
#
# backend가 먼저 떠서 /.well-known/jwks.json을 서빙하고 있어야 이 서비스의 인증 검증이 된다 —
# deploy-backend.sh를 먼저 실행할 것.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

IMAGE="ghcr.io/kb-investory/investory-simulation-api:latest"
OPENAI_API_KEY="${OPENAI_API_KEY:-}"

echo "[1/2] GHCR 로그인 + 이미지 pull..."
remote_exec loadtest-api-simulation-server "$ZONE_APP" "
  echo '$GHCR_TOKEN' | sudo docker login ghcr.io -u '$GHCR_USER' --password-stdin
  sudo docker pull $IMAGE
"

echo "[2/2] 컨테이너 기동 (AUTH_JWKS_URL -> backend $MAIN_API_IP, DB=$DB_HOST)..."
remote_exec loadtest-api-simulation-server "$ZONE_APP" "
  sudo docker rm -f simulation-api >/dev/null 2>&1 || true
  sudo docker run -d --name simulation-api --restart unless-stopped \
    -e MYSQL_HOST='$DB_HOST' \
    -e MYSQL_PORT=3306 \
    -e MYSQL_DB='$DB_NAME' \
    -e MYSQL_USER='$DB_USER' \
    -e MYSQL_PASSWORD='$DB_PASSWORD' \
    -e AUTH_JWKS_URL='http://${MAIN_API_IP}:8080/.well-known/jwks.json' \
    -e OPENAI_API_KEY='$OPENAI_API_KEY' \
    -p 8000:8000 \
    $IMAGE
"

echo "완료. simulation-api: http://${SIM_API_IP}:8000 (VPC 내부에서만 접근 가능)"
echo "OPENAI_API_KEY를 안 넘겼다면 LLM 관련 엔드포인트는 룰 기반 fallback으로 동작합니다."
