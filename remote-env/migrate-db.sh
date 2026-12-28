#!/usr/bin/env bash
# Cloud SQL(investory-mysql-db-loadtest)에 Flyway 스키마 적용 + securities 마스터 시딩.
# local-env/up.sh와 동일 패턴 — db_migrations/.env, seed_securities의 원본 설정은 안 건드리고
# 매번 명시적으로 로드테스트 DB를 가리킨다.
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

FLYWAY_IMAGE="${FLYWAY_IMAGE:-flyway/flyway:10}"

echo "[1/2] Flyway 마이그레이션 적용 (대상: $DB_HOST/$DB_NAME)..."
docker run --rm \
  -v "$BASE/db_migrations/flyway/sql:/flyway/sql" \
  "$FLYWAY_IMAGE" \
  -url="jdbc:mysql://${DB_HOST}:3306/${DB_NAME}?useSSL=false&allowPublicKeyRetrieval=true" \
  -user="$DB_USER" \
  -password="$DB_PASSWORD" \
  -connectRetries=10 \
  -connectRetriesInterval=3 \
  migrate

echo "[2/2] securities 마스터 시드..."
SEED_START_DATE="${SEED_START_DATE:-$(date -v-120d +%Y-%m-%d 2>/dev/null || date -d '120 days ago' +%Y-%m-%d)}"
(
  cd "$BASE/seed_securities"
  if [ ! -d .venv ]; then
    python3 -m venv .venv
    .venv/bin/pip install -q -r requirements.txt
  fi
  SEED_DB_URL="mysql+pymysql://${DB_USER}:${DB_PASSWORD}@${DB_HOST}:3306/${DB_NAME}?charset=utf8mb4" \
    SEED_START_DATE="$SEED_START_DATE" \
    .venv/bin/python seed_all.py
)

echo "완료. DB: $DB_HOST/$DB_NAME"
