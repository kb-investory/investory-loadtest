#!/usr/bin/env bash
# 전체 파이프라인을 한 번에: (기본) 볼륨 wipe -> env up -> provision -> backend 기동
# -> backend 워밍업(콜드스타트 노이즈 방지) -> k6 시나리오 1, 2 순서로 실행하고 마지막에
# PASS/FAIL 요약을 보여준다.
#
# 지금까지 겪은 실수들(볼륨 안 지우고 재실행, 순서 헷갈림, 종목코드 불일치, 콜드스타트로 인한
# connection reset 등)을 이 스크립트 하나로 흡수한다 — 매번 깨끗한 상태에서 시작하는 게
# 기본값이라 "왜 이전 데이터가 남아있지"류 혼란이 재발하지 않는다.
#
# 사용:
#   npm run test:all                          # 기본값(100명, 볼륨 wipe, LLM_ENABLED=false)
#   USER_COUNT=100 npm run test:all            # 규모 조정
#   WIPE=false npm run test:all                # 볼륨 유지하고 빠르게 반복 (스크립트만 고칠 때)
#   LLM_ENABLED=true npm run test:all          # LLM 포함 종단 테스트 (비용/요율제한 주의, USER_COUNT도 낮출 것)
#   GRAFANA=true npm run test:all              # InfluxDB+Grafana 자동 기동 + k6 지표를 거기로 흘려보냄
set -euo pipefail
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

WIPE="${WIPE:-true}"
USER_COUNT="${USER_COUNT:-100}"
HOST_PORT="${HOST_PORT:-8080}"
GRAFANA="${GRAFANA:-false}"
export LLM_ENABLED="${LLM_ENABLED:-false}"
export HOST_PORT
export USER_COUNT

step() { echo; echo "=== $1 ==="; }

if [ "$WIPE" = "true" ]; then
  step "[1/7] 기존 환경 정리 (볼륨 포함)"
  WIPE=true bash "$BASE/loadtest/local-env/down.sh"
else
  step "[1/7] 기존 환경 정리 건너뜀 (WIPE=false — 기존 볼륨 재사용)"
fi

step "[2/7] 로컬 환경 기동 (mysql-local + Flyway + mock_broker + securities)"
bash "$BASE/loadtest/local-env/up.sh"

step "[3/7] provisioning (${USER_COUNT}명)"
bash "$BASE/loadtest/local-env/provision.sh"

step "[4/7] backend 기동 (LLM_ENABLED=${LLM_ENABLED})"
bash "$BASE/loadtest/local-env/run-backend.sh"

step "[5/7] backend 준비 대기"
ready=false
for _ in $(seq 1 40); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${HOST_PORT}/broker/providers" 2>/dev/null || echo 000)"
  if [ "$code" != "000" ]; then
    echo "backend 응답 확인 (HTTP $code)"
    ready=true
    break
  fi
  sleep 2
done
if [ "$ready" != "true" ]; then
  echo "backend가 응답하지 않습니다 (docker logs kbinvestory-backend-loadtest 로 확인)" >&2
  exit 1
fi

# 2026-08-23에 실제로 겪은 문제: 막 뜬 backend에 곧바로 100 VU를 몰아치면 JIT/커넥션풀이
# 덜 데워진 상태라 일부 요청이 "connection reset by peer"(status 0)로 끊겼다 — 서버 로그엔
# 아무 흔적도 없었고, DB를 보면 실제로는 다 처리돼 있었다(응답만 못 받은 것). 워밍업된 backend로
# 같은 부하를 다시 쏘니 에러 0%였다(재현 안 됨) — 즉 콜드스타트 아티팩트였다. 매번 이 노이즈가
# 섞이지 않도록 실제 시나리오 실행 전에 가벼운 워밍업을 끼워넣는다.
step "[6/7] backend 워밍업 (콜드스타트로 인한 connection reset 방지 — 위 참고)"
WARMUP_REQUESTS="${WARMUP_REQUESTS:-30}"
WARMUP_TOKEN="$(node -e "console.log(JSON.parse(require('fs').readFileSync('$BASE/loadtest/fixtures/users.json'))[0].token)" 2>/dev/null || true)"
if [ -n "$WARMUP_TOKEN" ]; then
  for _ in $(seq 1 "$WARMUP_REQUESTS"); do
    curl -s -o /dev/null "http://localhost:${HOST_PORT}/broker/providers" -H "Authorization: Bearer $WARMUP_TOKEN" || true
  done
  echo "워밍업 요청 ${WARMUP_REQUESTS}건 완료 (읽기 전용 GET이라 데이터에 영향 없음)"
else
  echo "워밍업 스킵 (fixtures/users.json에서 토큰을 못 읽음)"
fi

K6_OUT_ARGS=()
if [ "$GRAFANA" = "true" ]; then
  step "[6.5/7] InfluxDB+Grafana 기동 (GRAFANA=true)"
  docker compose -f "$BASE/loadtest/local-env/observability-compose.yml" up -d
  K6_OUT_ARGS=(-o "influxdb=http://localhost:8086/k6")
  echo "k6 지표를 InfluxDB로 흘려보냅니다 — 브라우저로 http://localhost:3000 (Dashboards → Import → ID 2587)"
fi

step "[7/7] k6 시나리오 실행"
set +e
(cd "$BASE/loadtest" && k6 run "${K6_OUT_ARGS[@]}" scenarios/broker-sync.js)
BROKER_EXIT=$?
(cd "$BASE/loadtest" && k6 run "${K6_OUT_ARGS[@]}" scenarios/tendency-analysis.js)
TENDENCY_EXIT=$?
set -e

echo
echo "================ 요약 ================"
if [ "$BROKER_EXIT" -eq 0 ]; then
  echo "시나리오 1 (연동/재동기화) : PASS"
else
  echo "시나리오 1 (연동/재동기화) : THRESHOLD 실패 (k6 exit $BROKER_EXIT)"
fi
if [ "$TENDENCY_EXIT" -eq 0 ]; then
  echo "시나리오 2 (성향분석)      : PASS"
else
  echo "시나리오 2 (성향분석)      : THRESHOLD 실패 (k6 exit $TENDENCY_EXIT)"
fi
echo "========================================"
if [ "$GRAFANA" = "true" ]; then
  echo "Grafana: http://localhost:3000 (익명 접속, ID 2587 대시보드 임포트)"
fi
echo "backend는 계속 떠 있습니다. 정리하려면: npm run env:down && docker rm -f kbinvestory-backend-loadtest"
[ "$GRAFANA" = "true" ] && echo "Grafana/InfluxDB 정리: npm run observability:down"

if [ "$BROKER_EXIT" -ne 0 ] || [ "$TENDENCY_EXIT" -ne 0 ]; then
  exit 1
fi
