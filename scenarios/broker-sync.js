// 시나리오 1: 많은 계정이 동시에 증권사 계좌 연동/동기화를 진행하는 경우.
//
// 사전 준비: ../provision.mjs 실행 -> ../fixtures/users.json 생성.
// 대상 backend는 로컬 격리 환경(로컬 DB + 로컬 mock_broker)을 가리켜야 한다.
//
// 실행:
//   k6 run scenarios/broker-sync.js
//   k6 run -e BASE_URL=http://localhost:8080 scenarios/broker-sync.js

import http from 'k6/http';
import { check } from 'k6';
import { SharedArray } from 'k6/data';

const users = new SharedArray('users', () => JSON.parse(open('../fixtures/users.json')));
const BASE_URL = __ENV.BASE_URL || 'http://localhost:8080';

export const options = {
  scenarios: {
    concurrent_broker_link_and_sync: {
      executor: 'per-vu-iterations',
      vus: users.length,
      iterations: 1,
      maxDuration: '10m',
    },
  },
  thresholds: {
    // 스텝별로 스코프해서, 실패/지연이 연동(외부 mock_broker 호출+DB 쓰기)과 재동기화 중
    // 어느 쪽에서 나는지 k6 요약만 보고도 바로 구분되게 한다.
    'http_req_failed{step:connect}': ['rate<0.01'],
    'http_req_failed{step:resync}': ['rate<0.01'],
    'http_req_duration{step:connect}': ['p(95)<3000'],
    'http_req_duration{step:resync}': ['p(95)<3000'],
  },
};

export default function () {
  const u = users[__VU - 1];
  const headers = { Authorization: `Bearer ${u.token}`, 'Content-Type': 'application/json' };

  // 1) 계좌 연동 — CreateBrokerConnectionResponse가 최초 동기화 결과(syncResult)까지 포함해서
  //    돌려준다. fetch(mock_broker 호출)는 트랜잭션 밖, DB 쓰기는 REQUIRES_NEW로 분리되어 있어
  //    (BrokerAccountSyncService) 동시 요청 시 이 분리가 실제로 버티는지가 이 스텝의 관전 포인트.
  const connectRes = http.post(
    `${BASE_URL}/broker/connections`,
    JSON.stringify({ brokerId: u.brokerId, loginId: u.loginId, password: u.loginPassword }),
    { headers, tags: { step: 'connect' } },
  );
  const connectOk = check(connectRes, { '연동 201': (r) => r.status === 201 });
  if (!connectOk) {
    console.error(`[${u.loginId}] connect failed: ${connectRes.status} ${connectRes.body}`);
    return;
  }

  const connectionId = connectRes.json('connectionId');

  // 2) 명시적 재동기화 — 사용자가 나중에 수동 새로고침하는 흐름. existsInProgress 가드는
  //    같은 connectionId에 대한 동시 sync만 막으므로, 서로 다른 유저의 동시 재동기화는
  //    막히지 않는 정상 경로다.
  const syncRes = http.post(`${BASE_URL}/broker/connections/${connectionId}/sync`, null, {
    headers,
    tags: { step: 'resync' },
  });
  check(syncRes, { '재동기화 200': (r) => r.status === 200 });
}
