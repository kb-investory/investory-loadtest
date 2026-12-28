#!/usr/bin/env bash
# provision.mjs를 loadtest-k6-runner 안에서 실행한다 (mock_broker 내부 IP를 직접 호출해야 해서
# Mac에서는 못 함 — VPC 내부에서만 접근 가능). local-env/provision.sh와 동일하게, .env 전체를
# 옮기지 않고 필요한 값 3개만 뽑아서 넘긴다.
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

extract_env_value() {
  local file="$1" key="$2"
  grep -E "^${key}=" "$file" | tail -n1 | sed -E "s/^${key}=//; s/^\"(.*)\"\$/\1/; s/^'(.*)'\$/\1/"
}

JWT_PRIVATE_KEY_BASE64="$(extract_env_value "$BASE/backend/.env" JWT_PRIVATE_KEY)"
MOCK_ADMIN_USER="$(extract_env_value "$BASE/mock_broker/.env" MOCKBROKER_ADMIN_USER)"
MOCK_ADMIN_PASSWORD="$(extract_env_value "$BASE/mock_broker/.env" MOCKBROKER_ADMIN_PASSWORD)"
: "${JWT_PRIVATE_KEY_BASE64:?backend/.env에서 JWT_PRIVATE_KEY를 찾지 못했습니다}"
: "${MOCK_ADMIN_USER:?mock_broker/.env에서 MOCKBROKER_ADMIN_USER를 찾지 못했습니다}"
: "${MOCK_ADMIN_PASSWORD:?mock_broker/.env에서 MOCKBROKER_ADMIN_PASSWORD를 찾지 못했습니다}"

echo "[1/3] loadtest 레포(provision.mjs, scenarios, package.json)를 k6-runner로 전송..."
remote_exec loadtest-k6-runner "$ZONE_APP" "mkdir -p ~/loadtest/scenarios ~/loadtest/fixtures"
gcloud compute scp "$BASE/loadtest/provision.mjs" "$BASE/loadtest/package.json" "$BASE/loadtest/package-lock.json" \
  "loadtest-k6-runner:~/loadtest/" --project="$PROJECT" --zone="$ZONE_APP" --tunnel-through-iap
gcloud compute scp --recurse "$BASE/loadtest/scenarios" \
  "loadtest-k6-runner:~/loadtest/" --project="$PROJECT" --zone="$ZONE_APP" --tunnel-through-iap

echo "[2/3] npm install (mysql2)..."
remote_exec loadtest-k6-runner "$ZONE_APP" "cd ~/loadtest && npm install --omit=dev"

# provision.mjs가 읽는 나머지 옵션 env var들 — 호출자가 실제로 값을 준 것만 전달한다.
# 빈 문자열로라도 넘기면 provision.mjs의 `process.env.X ?? default`가 "설정됨"으로 보고
# 기본값 대신 빈 값을 그대로 써버린다(RUN_TAG 하나만 넘기고 나머지를 빠뜨려서 PRINCIPLES_PER_USER가
# 조용히 0으로 떨어졌던 사고 — 2026-08-24). 그래서 아예 안 준 옵션은 원격 명령에서도 완전히 뺀다.
PASSTHROUGH_VARS=""
for name in JWT_EXPIRE_SECONDS USER_COUNT TRADE_DAYS ORG_CODE ORG_NAME TEMPLATE_ID RUN_TAG PROD_CODES PROVISION_CONCURRENCY PRINCIPLES_PER_USER; do
  value="${!name:-}"
  if [ -n "$value" ]; then
    PASSTHROUGH_VARS="$PASSTHROUGH_VARS $name='$value'"
  fi
done

echo "[3/3] provision.mjs 실행 (mock_broker=$MOCK_BROKER_IP, DB=$DB_HOST, 추가 옵션:$PASSTHROUGH_VARS)..."
remote_exec loadtest-k6-runner "$ZONE_APP" "
  cd ~/loadtest
  JWT_PRIVATE_KEY_BASE64='$JWT_PRIVATE_KEY_BASE64' \
  MOCK_ADMIN_USER='$MOCK_ADMIN_USER' \
  MOCK_ADMIN_PASSWORD='$MOCK_ADMIN_PASSWORD' \
  MOCK_BASE_URL='http://${MOCK_BROKER_IP}' \
  DB_HOST='$DB_HOST' \
  DB_PORT=3306 \
  DB_NAME='$DB_NAME' \
  DB_USER='$DB_USER' \
  DB_PASSWORD='$DB_PASSWORD' \
  $PASSTHROUGH_VARS \
  node provision.mjs
"

echo "완료. fixtures/users.json이 loadtest-k6-runner 안에 생성됐습니다 (k6가 바로 씀)."
