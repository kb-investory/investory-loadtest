#!/usr/bin/env bash
# 부하테스트용 로컬 격리 환경 기동: mysql-local -> Flyway 스키마 -> mock_broker.
# backend/.env, mock_broker/.env, db_migrations/.env는 전부 공유 GCP DB를
# 가리키는 실제 설정이라 이 스크립트는 그 파일들을 하나도 건드리지 않는다:
#   - db_migrations/.env를 읽는 MigrateCli 대신 Flyway 공식 Docker 이미지를 직접 써서
#     로컬 DB를 명시적으로 지정한다.
#   - mock_broker는 docker-compose.override.yml로 DB_* 키만 얹어 오버라이드한다.
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FLYWAY_IMAGE="${FLYWAY_IMAGE:-flyway/flyway:10}"
MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD:-changeme}"

echo "[1/3] 로컬 MySQL(mysql-local) 기동..."
MYSQL_ROOT_PASSWORD="$MYSQL_ROOT_PASSWORD" \
  docker compose -f "$BASE/db_migrations/docker-compose.yml" up -d --wait mysql-local

echo "[2/3] Flyway 마이그레이션 적용 (db_migrations/.env는 사용하지 않음)..."
# mysql-local의 --wait 헬스체크가 통과해도, MySQL 공식 이미지는 최초(볼륨이 빈) 기동 시 초기화용
# 임시 인스턴스를 잠깐 띄웠다가 재시작하는 2단계 부팅을 한다 — 그 사이의 짧은 창을 헬스체크가
# 잡으면 "socket was closed by server"로 첫 연결이 끊긴다(2026-08-23 실제로 겪음).
# -connectRetries로 Flyway 자체가 재시도하게 해서 이 타이밍 이슈를 흡수한다.
docker run --rm \
  -v "$BASE/db_migrations/flyway/sql:/flyway/sql" \
  "$FLYWAY_IMAGE" \
  -url="jdbc:mysql://host.docker.internal:3306/kbinvestory_local?useSSL=false&allowPublicKeyRetrieval=true" \
  -user=root \
  -password="$MYSQL_ROOT_PASSWORD" \
  -connectRetries=10 \
  -connectRetriesInterval=3 \
  migrate

echo "[3/4] 로컬 mock_broker 기동 (mock_broker/.env는 그대로, DB_*만 오버라이드)..."
(
  cd "$BASE/mock_broker"
  docker compose -f docker-compose.yml -f "$BASE/loadtest/local-env/mock-broker.override.yml" up -d --build
)

echo "[4/4] securities 마스터 시드 (backend TradeIngestionService가 종목코드 해석에 필요 —"
echo "      mock_broker 시나리오 생성 자체는 이거 없이도 되지만, backend가 거래를 적재하려면"
echo "      이 테이블에 해당 종목코드가 있어야 한다. 없으면 '알 수 없는 종목코드'로 조용히"
echo "      스킵되고 sync_status는 SUCCESS로 남는다 — 2026-08-23에 실제로 겪은 문제)..."
SEED_START_DATE="${SEED_START_DATE:-$(date -v-120d +%Y-%m-%d 2>/dev/null || date -d '120 days ago' +%Y-%m-%d)}"
(
  cd "$BASE/seed_securities"
  if [ ! -d .venv ]; then
    python3 -m venv .venv
    .venv/bin/pip install -q -r requirements.txt
  fi
  SEED_DB_URL="mysql+pymysql://root:${MYSQL_ROOT_PASSWORD}@localhost:3306/kbinvestory_local?charset=utf8mb4" \
    SEED_START_DATE="$SEED_START_DATE" \
    .venv/bin/python seed_all.py
)

cat <<EOF

완료.
  MySQL       : localhost:3306 (root / $MYSQL_ROOT_PASSWORD)
  mock_broker : http://localhost

다음 단계:
  1) loadtest에서 provisioning: npm run provision
     (PROD_CODES를 바꿨다면 방금 seed_securities가 실제로 심은 종목 목록과 반드시 맞출 것 —
      안 맞으면 그 종목의 거래는 조용히 스킵된다)
  2) backend 로컬 기동: npm run backend:run  (또는 local-env/run-backend.sh)
EOF
