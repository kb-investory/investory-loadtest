#!/usr/bin/env bash
# 로컬 격리 환경 정리. 기본은 DB 볼륨을 보존한다(재실행 시 스키마/데이터 유지).
# WIPE=true로 실행하면 mysql-local 볼륨까지 삭제한다(다음 env:up이 스키마부터 새로 만듦) —
# provisioning을 여러 번 돌려 loginId/social_subject가 겹쳐 막힐 때 이걸로 초기화한다.
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WIPE="${WIPE:-false}"

docker rm -f kbinvestory-backend-loadtest >/dev/null 2>&1 || true
(
  cd "$BASE/mock_broker"
  docker compose -f docker-compose.yml -f "$BASE/loadtest/local-env/mock-broker.override.yml" down
)

if [ "$WIPE" = "true" ]; then
  docker compose -f "$BASE/db_migrations/docker-compose.yml" down -v
  echo "완료 (mysql-local 볼륨 삭제됨 — 다음 env:up은 스키마부터 새로 만듭니다)."
else
  docker compose -f "$BASE/db_migrations/docker-compose.yml" down
  echo "완료 (mysql-local 볼륨은 보존됨)."
fi
