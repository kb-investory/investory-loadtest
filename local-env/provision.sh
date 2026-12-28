#!/usr/bin/env bash
# provision.mjs 실행 래퍼. backend/.env, mock_broker/.env를 통째로 source하지 않고 필요한 값
# 3개(JWT_PRIVATE_KEY, MOCKBROKER_ADMIN_USER/PASSWORD)만 뽑아 쓴다 — mock_broker/.env의
# DB_HOST(공유 GCP)가 그대로 provision.mjs의 DB_HOST로 새어 들어가는 사고를 막기 위함.
# 나머지 DB_*는 항상 로컬 격리 값으로 고정한다.
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

extract_env_value() {
  local file="$1" key="$2"
  grep -E "^${key}=" "$file" | tail -n1 | sed -E "s/^${key}=//; s/^\"(.*)\"\$/\1/; s/^'(.*)'\$/\1/"
}

export JWT_PRIVATE_KEY_BASE64
JWT_PRIVATE_KEY_BASE64="$(extract_env_value "$BASE/backend/.env" JWT_PRIVATE_KEY)"
export MOCK_ADMIN_USER
MOCK_ADMIN_USER="$(extract_env_value "$BASE/mock_broker/.env" MOCKBROKER_ADMIN_USER)"
export MOCK_ADMIN_PASSWORD
MOCK_ADMIN_PASSWORD="$(extract_env_value "$BASE/mock_broker/.env" MOCKBROKER_ADMIN_PASSWORD)"

: "${JWT_PRIVATE_KEY_BASE64:?backend/.env에서 JWT_PRIVATE_KEY를 찾지 못했습니다}"
: "${MOCK_ADMIN_USER:?mock_broker/.env에서 MOCKBROKER_ADMIN_USER를 찾지 못했습니다}"
: "${MOCK_ADMIN_PASSWORD:?mock_broker/.env에서 MOCKBROKER_ADMIN_PASSWORD를 찾지 못했습니다}"

# 로컬 격리 환경 고정값 — up.sh/run-backend.sh와 동일. 필요하면 이 스크립트를 부를 때
# 이미 export된 값이 있으면 그걸 우선 쓴다(:-).
export MOCK_BASE_URL="${MOCK_BASE_URL:-http://localhost}"
export DB_HOST="${DB_HOST:-localhost}"
export DB_PORT="${DB_PORT:-3306}"
export DB_NAME="${DB_NAME:-kbinvestory_local}"
export DB_USER="${DB_USER:-root}"
export DB_PASSWORD="${DB_PASSWORD:-changeme}"
export USER_COUNT="${USER_COUNT:-100}"

cd "$BASE/loadtest"
node provision.mjs "$@"
