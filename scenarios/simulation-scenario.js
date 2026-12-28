// 시나리오 3: 많은 계정이 동시에 시뮬레이션 백테스트(POST /simulation/run)를 실행하는 경우.
//
// investory-simulation-api(파이썬/FastAPI)를 대상으로 한다 — broker-sync/tendency-analysis가
// 겨냥하는 kbinvestory-backend(Java)와는 별개 서비스다. 이 서비스는 토큰을 발급하지 않고
// backend가 서명한 JWT를 JWKS로 검증만 하므로, provision.mjs가 만든 fixtures/*.json을 그대로
// 재사용할 수 있다 — 다만 이 시나리오는 backend(계좌 연동)와 simulation-api(측정 대상) 두 서비스에
// 걸쳐 있어서 BASE_URL을 두 개 받는다.
//
// 사전 준비:
//   1) ../provision.mjs를 PRINCIPLES_PER_USER=1 이상으로 실행할 것. POST /simulation/run은
//      reserve_simulation_run_to_db -> _active_principle_set_id가 유저당 ACTIVE principle_sets를
//      무조건 요구한다(PERSONAL_BOT 참가 여부와 무관 — db_persistence.py 확인). 없으면 모든 요청이
//      500(SIMULATION_RUN_INTERNAL_ERROR)으로 실패한다. tendency-analysis.js용으로 이미 provisioning을
//      PRINCIPLES_PER_USER=0으로 돌려놨다면 반드시 다시 해야 한다(RUN_TAG를 바꿀 필요는 없음 —
//      ensurePrincipleSet은 기존 유저에 세트가 없을 때만 추가한다).
//   2) 계좌 연동이 되어 있어야 한다(resolve_account_id가 connection_status='CONNECTED' 요구) —
//      broker-sync.js를 먼저 돌렸거나, 이 스크립트의 setup()이 직접 연동한다(409는 이미 연동된
//      것으로 처리 — tendency-analysis.js와 동일 패턴).
//
// setup()이 두 단계로 나뉘는 이유: (a) backend에 계좌 연동 -> (b) simulation-api의 GET /overview로
// 실제 적격 기간(eligiblePeriod)과 accountId를 얻는다. POST /run의 periodStart/periodEnd 기본값
// (SimulationRunRequest, simulation_helpers.py)은 고정 문자열이라 provisioning 시점의 거래 데이터
// 범위와 어긋날 수 있다 — /overview가 실제 거래 일지 커버리지로 계산해주는 eligibleStartDate/
// eligibleEndDate를 써야 "거래내역 없음" 류의 SimulationDataError(422)를 피할 수 있다.
//
// #34: POST /run은 더 이상 동기가 아니다 — 검증/캐시 확인/DB 예약(run_sync_phase)만 마치고
// {simulationRunId, status: RUNNING, progressPercent, message}를 즉시 반환한다. 4개 참가자
// 백테스트, 몬테카를로, 분석, 리포트 생성(run_async_phase)은 bounded worker pool
// (SIMULATION_RUN_WORKERS, 기본 4)에서 처리되고, 클라이언트는 GET /{id}/status를 폴링해
// COMPLETED/FAILED를 확인해야 한다 — 그래서 여기선 submit(빠름을 검증)과 poll(실제 연산이
// 끝날 때까지 기다림)이 분리된다. submit 자체 지연은 sync phase(캐시 조회 + DB 예약)만
// 반영하므로 이제는 빨라야 정상이고, 실제 연산 부하는 poll이 COMPLETED에 도달하기까지 걸린
// 시간(sim_job_completion_ms)에 나타난다 — bounded worker pool 뒤에서 대기하는 시간까지
// 포함되므로 동시 요청 수가 워커 수를 넘으면 이 값이 늘어나는 게 정상이다(그게 이 패턴이
// GIL 경합을 격리하려고 도입된 이유, #32/#34).
// COMPLETED가 되면 GET /{id}로 상세를 한 번 더 조회해 executionTimingMs(서버가 스스로 측정한
// 단계별 dataLoad/backtest/monteCarlo/analytics/reportGeneration 소요시간)를 얻는다 — POST
// /run 응답에는 더 이상 이 필드가 없다(simulation.py get_simulation_detail이 in-memory
// SIMULATION_RUN_CACHE에서 꺼내 실어준다).
//
// 캐시 관련 주의: 동일 user_id + period_start/end + initial_capital + participant_types 조합으로
// 이미 완료된 실행이 있으면 find_existing_simulation_from_db가 캐시 히트로 즉시 반환한다
// (simulation_run_service.py _check_cache). 같은 fixture로 이 스크립트를 재실행하면 두 번째부터는
// 캐시 히트라 실제 백테스트 부하가 안 걸린다 — 순수 연산 부하를 다시 재보려면 RUN_TAG를 바꿔
// provisioning을 다시 돌리거나, period_start/end를 다르게 줄 것. sim_cache_hit 지표로 매 실행마다
// 확인 가능.
//
// 실행 (local-env):
//   k6 run scenarios/simulation-scenario.js
//   k6 run -e BASE_URL=http://localhost:8000 -e BROKER_BASE_URL=http://localhost:8080 scenarios/simulation-scenario.js
//
// 실행 (remote-env, run-k6.sh):
//   BROKER_BASE_URL=http://<main-api-ip>:8080 BASE_URL=http://<sim-api-ip>:8000 ./run-k6.sh simulation-scenario.js
//   (run-k6.sh는 현재 -e BASE_URL만 k6에 넘긴다 — BROKER_BASE_URL도 쓰려면 run-k6.sh의 k6 run 줄에
//    -e BROKER_BASE_URL="$BROKER_BASE_URL"를 추가할 것. 그 전까지는 로컬 기본값 http://localhost:8080로
//    떨어지므로 remote에서 그대로 돌리면 setup()의 연동 단계가 조용히 실패한다.)

import http from 'k6/http';
import { check, sleep } from 'k6';
import { SharedArray } from 'k6/data';
import { Trend, Rate } from 'k6/metrics';

const FIXTURES_FILE = __ENV.FIXTURES_FILE || '../fixtures/users.json';
const users = new SharedArray('users', () => JSON.parse(open(FIXTURES_FILE)));
const BASE_URL = __ENV.BASE_URL || 'http://localhost:8000';
const BROKER_BASE_URL = __ENV.BROKER_BASE_URL || 'http://localhost:8080';
const STATUS_POLL_INTERVAL_S = Number(__ENV.STATUS_POLL_INTERVAL_S || 1);
// #34: 이제 폴링이 기다리는 대상은 background 저장 지연이 아니라 run_async_phase 전체
// (dataLoad+backtest+monteCarlo+analytics+report)다. bounded worker pool 뒤에서 큐잉될
// 수 있으므로 이전 기본값(20s)은 VU 수가 워커 수를 넘는 순간 바로 타임아웃난다 — 첫 실측
// 전이라 넉넉하게 잡는다.
const STATUS_MAX_WAIT_S = Number(__ENV.STATUS_MAX_WAIT_S || 120);

// 서버가 스스로 잰 단계별 소요시간(executionTimingMs) 그대로 옮겨 담는 지표들 — p95 급증의
// 원인이 DB 데이터 로딩인지, 백테스트 연산인지, 몬테카를로(RANDOM_BOT 500회 시뮬레이션)인지,
// 분석/리포트 생성인지를 http_req_duration 하나로는 구분할 수 없어서 나눈다.
const simDataLoadMs = new Trend('sim_data_load_ms', true);
const simBacktestMs = new Trend('sim_backtest_ms', true);
const simMonteCarloMs = new Trend('sim_monte_carlo_ms', true);
const simAnalyticsMs = new Trend('sim_analytics_ms', true);
const simReportGenerationMs = new Trend('sim_report_generation_ms', true);
const simPersistenceReservationMs = new Trend('sim_persistence_reservation_ms', true);
// find_existing_simulation_from_db 캐시 히트 여부 — 히트 실행은 실제 연산 부하가 아니므로 다른
// 지표들과 같이 보고 "이번 결과가 진짜 연산 부하를 반영하는지" 판단해야 한다.
const simCacheHit = new Rate('sim_cache_hit');
const simRunSuccess = new Rate('sim_run_success');
// #34: submit(RUNNING 응답)부터 GET /status가 COMPLETED/FAILED를 보고할 때까지 걸린 시간 —
// bounded worker pool 대기 시간을 포함한, 사용자가 실제로 결과를 보기까지 기다리는 전체 지연.
// 이 패턴을 도입한 목적 자체가 이 값이므로 이전(sim_persist_completion_duration, background
// 저장 지연만 재던 보조 지표)과는 의미가 다르다.
const simJobCompletionMs = new Trend('sim_job_completion_ms', true);
// #32/#34: dataLoad가 뭉뚱그려진 값이라 정확한 범인을 못 짚어서, simulation_run_service.py에
// 하위 단계별 계측(executionTimingMs.dataLoadBreakdownMs)을 추가했다 — 특히 benchmarkDataKrx는
// _load_data() 안에서 유일한 외부(우리 DB가 아닌) 네트워크 호출이라 동시 요청 시 급증할
// 1순위 후보다.
const simDataLoadRepositoryInitMs = new Trend('sim_data_load_repository_init_ms', true);
const simDataLoadResolveAccountMs = new Trend('sim_data_load_resolve_account_ms', true);
const simDataLoadInitialSnapshotMs = new Trend('sim_data_load_initial_snapshot_ms', true);
const simDataLoadDailyPricesMs = new Trend('sim_data_load_daily_prices_ms', true);
const simDataLoadBenchmarkKrxMs = new Trend('sim_data_load_benchmark_krx_ms', true);
const simDataLoadActualTradesMs = new Trend('sim_data_load_actual_trades_ms', true);
const simDataLoadDisclosuresMs = new Trend('sim_data_load_disclosures_ms', true);
const simDataLoadQualityMs = new Trend('sim_data_load_quality_ms', true);

export function setup() {
  const connectRequests = users.map((u) => ({
    method: 'POST',
    url: `${BROKER_BASE_URL}/broker/connections`,
    body: JSON.stringify({ brokerId: u.brokerId, loginId: u.loginId, password: u.loginPassword }),
    params: {
      headers: { Authorization: `Bearer ${u.token}`, 'Content-Type': 'application/json' },
      tags: { step: 'setup_connect' },
    },
  }));
  const connectResponses = http.batch(connectRequests);
  connectResponses.forEach((res, i) => {
    if (res.status === 201 || res.status === 409) {
      return;
    }
    console.error(`[setup] ${users[i].loginId} 연동 실패: ${res.status} ${res.body}`);
  });

  // simulation-api가 계산해주는 실제 적격 기간을 유저별로 얻는다 — 고정 기본값으로 POST /run을
  // 쏘면 거래 데이터 범위와 안 맞아 422가 날 수 있다(위 헤더 주석 참고).
  const overviewRequests = users.map((u) => ({
    method: 'GET',
    url: `${BASE_URL}/simulation/overview`,
    params: {
      headers: { Authorization: `Bearer ${u.token}` },
      tags: { step: 'setup_overview' },
    },
  }));
  const overviewResponses = http.batch(overviewRequests);

  // users[i]와 인덱스가 그대로 맞는 배열로 돌려준다(길이를 필터링하지 않음) — 아래 executor가
  // vus: users.length로 VU 번호를 fixture 순서에 1:1 대응시키므로(tendency-analysis.js와 동일
  // 컨벤션), 여기서 건너뛸 유저를 배열에서 제거해버리면 default()의 users[__VU-1] 매핑이 깨져
  // 서로 다른 VU가 같은 유저를 중복 실행하게 된다. 대신 준비 안 된 자리엔 null을 넣는다.
  let readyCount = 0;
  const perUser = overviewResponses.map((res, i) => {
    const u = users[i];
    if (res.status !== 200) {
      console.error(`[setup] ${u.loginId} overview 조회 실패: ${res.status} ${res.body}`);
      return null;
    }
    const body = res.json();
    if (!body.isReady || !body.eligiblePeriod || !body.eligiblePeriod.startDate) {
      console.log(`[setup] ${u.loginId} 시뮬레이션 준비 안 됨(거래내역/일지 부족) — 건너뜀`);
      return null;
    }
    readyCount++;
    return {
      accountId: body.accountId,
      periodStart: body.eligiblePeriod.startDate,
      periodEnd: body.eligiblePeriod.endDate,
    };
  });

  console.log(`[setup] 실행 대상 ${readyCount}명, 건너뜀 ${users.length - readyCount}명`);
  return { perUser };
}

export const options = {
  // k6 기본 setupTimeout(60s)로는 부족했다 — setup()이 connect 배치 하나, overview 배치 하나를
  // VU 수만큼(순차 X, http.batch라 배치 내부는 동시 전송이지만) 두 번 왕복하는데, 50명부터
  // 60초를 넘겨 "setup() execution timed out"으로 통째로 실패했다(2026-08-24 실측).
  setupTimeout: '3m',
  scenarios: {
    concurrent_simulation_run: {
      executor: 'per-vu-iterations',
      vus: users.length,
      iterations: 1,
      maxDuration: '10m',
    },
  },
  thresholds: {
    // #34: submit은 이제 sync phase(캐시 조회 + DB 예약)만 하므로 무거운 연산과 무관하게
    // 빨라야 정상이다 — 예전(동기 시절) p(95)<15000과 달리 여기는 타이트하게 잡는다.
    'http_req_failed{step:submit}': ['rate<0.05'],
    'http_req_duration{step:submit}': ['p(95)<2000'],
    sim_run_success: ['rate>0.95'],
    // sim_job_completion_ms(실제 연산+워커풀 대기 포함 총 지연)는 첫 실측 전이라 threshold를
    // 걸지 않는다 — SIMULATION_RUN_WORKERS(기본 4) 대비 동시 요청 수에 따라 정상적으로도
    // 크게 늘어날 수 있어서, 먼저 분포를 보고 워커 수를 튜닝한 뒤에 값을 정할 것(#34).
  },
};

export default function (data) {
  const u = users[__VU - 1];
  const prep = data.perUser[__VU - 1];
  if (!prep) {
    // setup()에서 이미 건너뛰기로 표시된 유저 — 로그도 그때 남겼으니 여기선 조용히 종료한다.
    return;
  }
  const headers = { Authorization: `Bearer ${u.token}`, 'Content-Type': 'application/json' };

  const runRes = http.post(
    `${BASE_URL}/simulation/run`,
    JSON.stringify({
      accountId: prep.accountId,
      periodStart: prep.periodStart,
      periodEnd: prep.periodEnd,
    }),
    { headers, tags: { step: 'submit' } },
  );

  const submitOk = check(runRes, { '시뮬레이션 제출 200': (r) => r.status === 200 });
  simRunSuccess.add(submitOk ? 1 : 0);
  if (!submitOk) {
    console.error(`[${u.loginId}] run failed: ${runRes.status} ${runRes.body}`);
    return;
  }

  const body = runRes.json();
  const simulationRunId = body.simulationRunId;
  if (!simulationRunId) {
    console.error(`[${u.loginId}] submit 응답에 simulationRunId 없음: ${runRes.body}`);
    return;
  }

  // #34: find_existing_simulation_from_db 캐시 히트면 submit 자체가 곧장 COMPLETED를
  // 반환한다 — 폴링할 것도, 이번 실행의 executionTimingMs도 없다(그건 캐시를 만든 과거
  // 실행의 값이라 이번 요청의 부하와 무관해서 안 실음).
  if (body.status === 'COMPLETED') {
    simCacheHit.add(1);
    simJobCompletionMs.add(0);
    return;
  }
  simCacheHit.add(0);

  const pollStart = Date.now();
  let finalStatus = null;
  for (let waited = 0; waited < STATUS_MAX_WAIT_S; waited += STATUS_POLL_INTERVAL_S) {
    const statusRes = http.get(`${BASE_URL}/simulation/${simulationRunId}/status`, {
      headers,
      tags: { step: 'status_poll' },
    });
    if (statusRes.status === 200) {
      const status = statusRes.json('status');
      if (status === 'COMPLETED' || status === 'FAILED') {
        finalStatus = status;
        break;
      }
    }
    sleep(STATUS_POLL_INTERVAL_S);
  }

  if (finalStatus === null) {
    console.error(`[${u.loginId}] simulationRunId=${simulationRunId} 완료 확인 타임아웃(${STATUS_MAX_WAIT_S}s)`);
    return;
  }
  simJobCompletionMs.add(Date.now() - pollStart);
  if (finalStatus === 'FAILED') {
    console.error(`[${u.loginId}] simulationRunId=${simulationRunId} 실행 FAILED`);
    return;
  }

  // 완료됐으니 상세 조회로 이번 실행의 executionTimingMs(서버 자체 계측)를 얻는다 — POST
  // /run 응답에는 더 이상 없다(위 헤더 주석 참고).
  const detailRes = http.get(`${BASE_URL}/simulation/${simulationRunId}`, {
    headers,
    tags: { step: 'detail_fetch' },
  });
  if (detailRes.status !== 200) {
    console.error(`[${u.loginId}] simulationRunId=${simulationRunId} 상세 조회 실패: ${detailRes.status}`);
    return;
  }
  const detail = detailRes.json();
  const timing = detail.executionTimingMs || {};
  if (typeof timing.dataLoad === 'number') simDataLoadMs.add(timing.dataLoad);
  if (typeof timing.backtest === 'number') simBacktestMs.add(timing.backtest);
  if (typeof timing.monteCarlo500Runs === 'number') simMonteCarloMs.add(timing.monteCarlo500Runs);
  if (typeof timing.analytics === 'number') simAnalyticsMs.add(timing.analytics);
  if (typeof timing.reportGeneration === 'number') simReportGenerationMs.add(timing.reportGeneration);
  if (typeof timing.persistenceReservation === 'number') {
    simPersistenceReservationMs.add(timing.persistenceReservation);
  }

  const breakdown = timing.dataLoadBreakdownMs || {};
  if (typeof breakdown.repositoryInit === 'number') simDataLoadRepositoryInitMs.add(breakdown.repositoryInit);
  if (typeof breakdown.resolveAccountId === 'number') simDataLoadResolveAccountMs.add(breakdown.resolveAccountId);
  if (typeof breakdown.loadInitialSnapshot === 'number') simDataLoadInitialSnapshotMs.add(breakdown.loadInitialSnapshot);
  if (typeof breakdown.loadDailyPrices === 'number') simDataLoadDailyPricesMs.add(breakdown.loadDailyPrices);
  if (typeof breakdown.benchmarkDataKrx === 'number') simDataLoadBenchmarkKrxMs.add(breakdown.benchmarkDataKrx);
  if (typeof breakdown.loadActualTrades === 'number') simDataLoadActualTradesMs.add(breakdown.loadActualTrades);
  if (typeof breakdown.loadDisclosures === 'number') simDataLoadDisclosuresMs.add(breakdown.loadDisclosures);
  if (typeof breakdown.assessTradePriceQuality === 'number') simDataLoadQualityMs.add(breakdown.assessTradePriceQuality);

  if (detail.excludedParticipants && detail.excludedParticipants.length > 0) {
    console.log(`[${u.loginId}] 참가자 제외됨: ${JSON.stringify(detail.excludedParticipants)}`);
  }
}
