// 시나리오 2: 많은 계정이 동시에 성향분석 요청을 진행하는 경우.
//
// setup()에서 계좌 연동(+최초 동기화)을 먼저 끝내 거래 데이터를 채워두고, 측정 구간(default
// 함수)은 POST /tendency/analyses 자체의 동시성 부하만 본다 — 동기화 부하와 섞이지 않도록 분리.
//
// #207로 API가 동기 -> 비동기(job 패턴)로 바뀌었다: POST /tendency/analyses는 이제 202를 즉시
// 반환하고(REQUESTED 상태 행만 만들고 실제 6개 항목 계산은 analysisRunExecutor로 위임), 실제
// 완료 여부는 GET /tendency/analyses/{analysisRunId}를 폴링해 run.runStatus가 SUCCESS/FAILED가
// 될 때까지 확인해야 한다. 그래서 이 스크립트는 두 스텝으로 나뉜다:
//   - submit: POST 응답 자체의 지연 (이제 6개 항목 계산을 안 기다리므로 원래는 빨라야 정상)
//   - poll:   완료까지 폴링하는 각 GET 요청 (개별 응답 자체는 가볍고, threshold 대상 아님)
// 그리고 커스텀 메트릭으로 "제출~완료까지 실제 걸린 시간"과 "즉시 거부율/최종 성공률"을 따로 잰다.
//
// analysisRunExecutor(core5/max10/queue100, AsyncConfig.java)가 1000 VU보다 훨씬 작기 때문에,
// 제출이 몰리면 POST 자체는 202로 응답하되 body의 runStatus가 곧장 FAILED로 올 수 있다(큐 포화 —
// AnalysisRunService.runAnalysis()가 RejectedExecutionException을 잡아 즉시 FAILED 처리). 이건
// "요청 실패"가 아니라 "202는 받았지만 즉시 거부됨" — analyze_accepted 메트릭으로 구분해서 본다.
// 이 풀 크기의 실제 적정값을 이 loadtest로 재측정해서 정하는 것 자체가 #207 후속 작업이다
// (AsyncConfig.java의 analysisRunExecutor 주석 참고) — 즉 초반엔 거부율이 높게 나오는 게 정상이고,
// 그 수치 자체가 다음으로 풀 크기를 얼마로 올려야 할지의 근거가 된다.
//
// 재실행 시 주의: 사용자당 진행 중(REQUESTED/RUNNING)인 분석이 있으면 재요청 시 409
// (TDC_004 ANALYSIS_ALREADY_IN_PROGRESS)가 난다. 이 스크립트는 완료(SUCCESS/FAILED)까지 폴링을
// 마치고 끝나므로 정상적으로 한 번 완주하면 문제없지만, 중간에 중단했거나 여러 세션이 같은
// fixture로 동시에 돌리면 이 409를 만날 수 있다.
//
// LLM 호출 관련 주의: 6개 분석 항목 중 "원칙 이행 성향" 1개는 실제 OpenAI(gpt-5-nano)를 호출한다
// (tendencyLlmExecutor, core5/max10). 순수 backend 용량을 보려면 대상 backend를 LLM_ENABLED=false로
// 띄운 상태에서 이 스크립트를 돌릴 것. LLM 포함 종단 테스트는 비용/요율제한 때문에 훨씬 낮은 VU
// 수로 별도 실행 권장.
//
// 실행:
//   k6 run scenarios/tendency-analysis.js
//   k6 run -e BASE_URL=http://localhost:8080 scenarios/tendency-analysis.js
//   k6 run -e POLL_INTERVAL_S=0.5 -e MAX_WAIT_S=30 scenarios/tendency-analysis.js
//   k6 run -e FIXTURES_FILE=../fixtures/users-llm50.json scenarios/tendency-analysis.js   # LLM 포함 종단 테스트용 소규모 fixture

import http from 'k6/http';
import { check, sleep } from 'k6';
import { SharedArray } from 'k6/data';
import { Trend, Rate } from 'k6/metrics';

const FIXTURES_FILE = __ENV.FIXTURES_FILE || '../fixtures/users.json';
const users = new SharedArray('users', () => JSON.parse(open(FIXTURES_FILE)));
const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';
const POLL_INTERVAL_S = Number(__ENV.POLL_INTERVAL_S || 0.5);
// analysisRunExecutor 큐가 1000 VU 버스트를 전부 받아들이도록 늘린 뒤(#207 후속), 1000개가 워커
// 풀을 통해 다 처리되는 데 최대 ~46초가 걸리는 게 관측됐다(2026-08-24). 예전 기본값 30초는 이
// 꼬리를 못 잡아 실제로는 성공한 작업을 "타임아웃"으로 잘못 기록했다 — 여유를 두고 90초로 잡는다.
const MAX_WAIT_S = Number(__ENV.MAX_WAIT_S || 90);

// 제출~완료(SUCCESS/FAILED 확정)까지 클라이언트 체감 총 소요시간. 폴링 간격만큼의 오차는 있지만
// (최대 POLL_INTERVAL_S 초), "사용자가 결과를 보기까지 실제로 얼마나 기다리는가"를 재는 게 목적이라
// 개별 GET 응답시간보다 이게 진짜 측정 대상이다.
const analyzeCompletionDuration = new Trend('analyze_completion_duration', true);
// 제출이 즉시 접수됐는지(REQUESTED) 아니면 analysisRunExecutor 큐 포화로 곧장 거부됐는지(FAILED,
// 202 body 안에서 판별 — HTTP 상태코드로는 구분 안 됨).
const analyzeAccepted = new Rate('analyze_accepted');
// 최종적으로 SUCCESS까지 간 비율 — 즉시거부(FAILED)와 실행 중 실패(FAILED) 둘 다 실패로 센다.
const analyzeSuccess = new Rate('analyze_success');

export function setup() {
  const requests = users.map((u) => ({
    method: 'POST',
    url: `${BASE_URL}/broker/connections`,
    body: JSON.stringify({ brokerId: u.brokerId, loginId: u.loginId, password: u.loginPassword }),
    params: {
      headers: { Authorization: `Bearer ${u.token}`, 'Content-Type': 'application/json' },
      tags: { step: 'setup_connect' },
    },
  }));
  // setup은 단일 실행 컨텍스트지만 http.batch는 내부적으로 병렬 처리한다 — 준비 단계를
  // 사용자 수만큼 직렬로 기다리지 않기 위함.
  const responses = http.batch(requests);
  responses.forEach((res, i) => {
    // 같은 fixture로 재실행하거나 broker-sync.js를 먼저 돌린 경우 이미 연동돼 있는 게
    // 정상이다 (BRK_002 이미 연동된 증권사) — 이건 실패가 아니라 준비 완료 상태.
    if (res.status === 201) {
      return;
    }
    if (res.status === 409) {
      console.log(`[setup] ${users[i].loginId} 이미 연동됨 — 기존 데이터 재사용`);
      return;
    }
    console.error(`[setup] ${users[i].loginId} 연동 실패: ${res.status} ${res.body}`);
  });
}

export const options = {
  scenarios: {
    concurrent_tendency_analysis: {
      executor: 'per-vu-iterations',
      vus: users.length,
      iterations: 1,
      // 각 VU가 제출 후 완료까지 폴링하므로(최대 MAX_WAIT_S초) 여유를 둔다.
      maxDuration: '10m',
    },
  },
  thresholds: {
    // setup의 연동 호출은 위 사유로 409가 정상 케이스라 이 threshold에서 제외한다.
    // submit(POST) 자체는 이제 6개 항목 계산을 기다리지 않으므로 빠르고 실패가 거의 없어야 한다.
    'http_req_failed{step:submit}': ['rate<0.01'],
    'http_req_duration{step:submit}': ['p(95)<1000'],
    // 실제 SLO: 사용자가 제출부터 결과 확인까지 체감하는 총 시간. 예전 동기 API 기준값(p95<3000)을
    // 그대로 우선 적용해본다 — analysisRunExecutor 풀 크기가 이 값을 만족하는지가 이번 측정 목적.
    analyze_completion_duration: ['p(95)<3000'],
    analyze_success: ['rate>0.99'],
  },
};

export default function () {
  const u = users[__VU - 1];
  const headers = { Authorization: `Bearer ${u.token}` };
  const submitTime = Date.now();

  const submitRes = http.post(`${BASE_URL}/tendency/analyses`, null, { headers, tags: { step: 'submit' } });
  const submitOk = check(submitRes, { '분석 접수 202': (r) => r.status === 202 });
  if (!submitOk) {
    console.error(`[${u.loginId}] submit failed: ${submitRes.status} ${submitRes.body}`);
    analyzeAccepted.add(0);
    analyzeSuccess.add(0);
    return;
  }

  const body = submitRes.json();
  const analysisRunId = body.analysisRunId;
  let runStatus = body.runStatus;
  analyzeAccepted.add(runStatus === 'REQUESTED' ? 1 : 0);

  // 큐 포화로 제출 시점에 곧장 FAILED가 온 경우 — analysisRunExecutor가 이 요청을 아예 시작하지도
  // 못한 것이므로 폴링할 대상이 없다(#207 AsyncConfig.java 주석: 풀 크기는 loadtest로 정한다).
  if (runStatus === 'REQUESTED') {
    for (let waited = 0; waited < MAX_WAIT_S; waited += POLL_INTERVAL_S) {
      sleep(POLL_INTERVAL_S);
      const pollRes = http.get(`${BASE_URL}/tendency/analyses/${analysisRunId}`, {
        headers,
        tags: { step: 'poll' },
      });
      if (pollRes.status !== 200) {
        continue;
      }
      runStatus = pollRes.json('run.runStatus');
      if (runStatus === 'SUCCESS' || runStatus === 'FAILED') {
        break;
      }
    }
  }

  analyzeCompletionDuration.add(Date.now() - submitTime);
  const success = runStatus === 'SUCCESS';
  analyzeSuccess.add(success ? 1 : 0);
  check(runStatus, { '분석 완료(SUCCESS)': (s) => s === 'SUCCESS' });
  if (!success) {
    console.error(`[${u.loginId}] analysisRunId=${analysisRunId} 최종상태=${runStatus}`);
  }
}
