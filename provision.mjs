// 부하테스트용 mock_broker 계정 + backend users/broker_providers 시딩 + JWT 발급 스크립트.
//
// 로컬 격리 환경 전제 (공유 GCP DB를 건드리지 않기 위함):
//   1) db_migrations: `docker compose up -d mysql-local` 후 `./gradlew run` (Flyway V1~V16 적용)
//   2) mock_broker/.env: DB_HOST=host.docker.internal, DB_PORT=3306, DB_NAME=kbinvestory_local,
//      DB_USER=root, DB_PASSWORD=<mysql-local의 MYSQL_ROOT_PASSWORD>, MOCKBROKER_QUOTE_ENABLED=true(기본값)
//      로 맞춘 뒤 `docker compose up -d` (호스트에서는 http://localhost 로 접근 — compose가 80:8080 매핑)
//
// seed_securities 불필요: /mock/admin/templates/generate는 prodCodes를 명시하면 backend의
// securities 테이블을 전혀 안 보고, mock_broker가 네이버 금융에서 그 종목들의 실제 과거 시세를
// 직접 조회해 시나리오를 만든다(ScenarioService.generateHistoricalTemplate ->
// MarketQuoteService.fetchHistoricalPrices). 로컬 마스터 데이터 시딩 단계 자체가 없다.
//
// 실행:
//   npm install
//   MOCK_ADMIN_USER=... MOCK_ADMIN_PASSWORD=... JWT_PRIVATE_KEY_BASE64=... USER_COUNT=50 \
//     npm run provision
//
// JWT_PRIVATE_KEY_BASE64는 backend .env의 JWT_PRIVATE_KEY 값을 그대로 쓰면 된다 (로컬 고정 키,
// PKCS8 DER를 base64 인코딩한 값 — PEM 변환 불필요, 이 스크립트가 직접 처리한다).
//
// 재실행 시 계정이 겹치지 않게 하려면 RUN_TAG를 바꿔서 실행한다 (예: RUN_TAG=loadtest-2 ...).
//
// 출력: fixtures/users.json — k6가 그대로 읽을 수 있는 {userId, token, brokerId, loginId, loginPassword}[] 배열.

import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import mysql from 'mysql2/promise';

const config = {
  mockBaseUrl: process.env.MOCK_BASE_URL ?? 'http://localhost',
  mockAdminUser: required('MOCK_ADMIN_USER'),
  mockAdminPassword: required('MOCK_ADMIN_PASSWORD'),
  dbHost: process.env.DB_HOST ?? 'localhost',
  dbPort: Number(process.env.DB_PORT ?? 3306),
  dbName: process.env.DB_NAME ?? 'kbinvestory_local',
  dbUser: process.env.DB_USER ?? 'root',
  dbPassword: process.env.DB_PASSWORD ?? 'changeme',
  jwtPrivateKeyBase64: required('JWT_PRIVATE_KEY_BASE64'),
  jwtExpireSeconds: Number(process.env.JWT_EXPIRE_SECONDS ?? 4 * 60 * 60),
  userCount: Number(process.env.USER_COUNT ?? 50),
  tradeDays: Number(process.env.TRADE_DAYS ?? 90),
  orgCode: process.env.ORG_CODE ?? 'L9990001A',
  orgName: process.env.ORG_NAME ?? '부하테스트증권(모의)',
  templateId: process.env.TEMPLATE_ID ?? 'loadtest-90d',
  runTag: process.env.RUN_TAG ?? 'loadtest',
  // mock_broker의 템플릿 생성 자체는 이 코드가 backend의 securities 테이블에 있는지 전혀 안 본다
  // (네이버에서 직접 시세를 끌어옴). 하지만 backend의 TradeIngestionService.ingestTrades ->
  // MarketDataPort.resolveByCodes는 backend 자체 securities 테이블로 종목코드를 해석하고,
  // 못 찾으면 "알 수 없는 종목코드"로 그 거래를 조용히 스킵한다(예외 없음 — sync_status는
  // SUCCESS로 남고 insertedTradeCount만 줄어듦). 그래서 여기 코드는 seed_securities.py가
  // 실제로 심는 종목(KOSPI 시총 상위 20 + KOSDAQ 상위 10, 총 30개)과 반드시 일치해야 한다 —
  // 아래 목록은 seed_securities 실행 결과로 직접 확인된 값. 목록이 바뀌면(seed_securities 필터
  // 로직 변경 등) 이 값도 같이 맞춰야 한다.
  //
  // 2026-08-23: 8개(사실상 securities와 안 맞는 2개 제외 6개)로 좁혀 쓰다가, 수천 개 계좌가 같은
  // 6개 종목의 trade_matches 행에 동시에 쓰기 경쟁을 벌여 InnoDB 데드락
  // (MySQLTransactionRollbackException)이 대량 발생하는 걸 확인했다 — trade_matches.security_id가
  // FK+인덱스라 낮은 카디널리티에서 특히 취약함. 30개 전부로 넓혀 계좌별 거래를 더 분산시킨다.
  prodCodes: (process.env.PROD_CODES ?? '005930,000660,402340,009150,005380,373220,207940,028260,'
    + '012450,032830,105560,000270,329180,034020,055550,012330,068270,034730,006400,035420,'
    + '196170,086520,247540,277810,036930,240810,028300,058470,039030,298380')
    .split(',')
    .map((code) => code.trim())
    .filter(Boolean),
  // mock_broker PR #13(2026-08-23, origin/main 반영됨)이 ScenarioService의 인스턴스 전역
  // synchronized 락을 (clientId, loginId) 단위 락으로 좁혔다 — 서로 다른 loginId(우리 provisioning
  // 계정들은 전부 다름)끼리는 이제 진짜 병렬로 처리된다. 예전엔 8 정도로 낮게 잡아야 했지만
  // (전역 락이라 올려봤자 네트워크 왕복만 겹치는 정도였음) 이제는 서버 쪽 병목이 사실상 풀렸으니
  // 더 올려도 된다. 그래도 무제한으로 두진 않는다 — mock_broker의 bcrypt 해싱 자체는 여전히
  // CPU 바운드라(회원가입 시 비밀번호 해시 생성) 너무 높이면 그쪽 CPU 경합으로 오히려 손해.
  provisionConcurrency: Number(process.env.PROVISION_CONCURRENCY ?? 25),
  // 기본 0(비활성) — LLM_ENABLED=true 종단 테스트 전용. PrincipleAdherenceAnalysisService의
  // "원칙 이행 성향"(6번) 항목은 유저에게 ACTIVE 상태 principle_sets/principle_set_items가
  // 있어야만 LLM을 실제로 호출한다(없으면 즉시 판정불가로 끝나 LLM 경로를 아예 안 탐 — 2026-08-24
  // 50 VU LLM_ENABLED=true 테스트에서 실제로 이렇게 확인됨). 이 값을 1 이상으로 주면 유저당 그
  // 개수만큼 원칙을 심어서 매 분석 요청이 진짜 LLM(classify + grade, 원칙당 2회) 경로를 타게 한다.
  principlesPerUser: Number(process.env.PRINCIPLES_PER_USER ?? 0),
};

function required(name) {
  const value = process.env[name];
  if (!value) throw new Error(`환경변수 ${name}가 필요합니다.`);
  return value;
}

function base64url(buf) {
  return buf.toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

// backend(JwtTokenProvider.java)의 keyId 계산과 동일한 RFC 7638 JWK SHA-256 Thumbprint —
// idFromThumbprint()가 RSA 공개키(n, e)만으로 결정론적으로 계산하므로, 여기서도 개인키에서
// 파생한 공개키로 오프라인 재계산할 수 있다(backend가 떠 있을 필요 없음 — provisioning은
// 원래 backend:run보다 먼저 실행되는 순서라 이게 중요하다). 필드 순서(e, kty, n 알파벳순)와
// 공백 없는 직렬화가 RFC 7638 스펙이며, Node의 export({format:'jwk'})가 RSA 공개키에 대해
// 정확히 {kty, n, e} 세 필드만 반환하므로 그대로 재정렬해 쓰면 된다.
function computeKeyId(privateKey) {
  const publicKey = crypto.createPublicKey(privateKey);
  const jwk = publicKey.export({ format: 'jwk' });
  const canonical = JSON.stringify({ e: jwk.e, kty: jwk.kty, n: jwk.n });
  return base64url(crypto.createHash('sha256').update(canonical, 'utf8').digest());
}

// JwtTokenProvider.createToken(RS256, subject=userId, claim tokenType=ACCESS)과 동일한 클레임
// 구조 + kid 헤더를 재현한다. backend 자체 검증(JwtAuthenticationFilter)은 고정 public key만
// 보므로 kid가 없어도 통과하지만, JWKS로 검증하는 외부 서비스(investory-simulation-api의
// PyJWKClient 등)는 kid로 서명 키를 찾으므로 이게 없으면 전부 401이 난다(2026-08-24 실제로
// 겪음 — get_signing_key_from_jwt가 "Unable to find a signing key that matches: None").
function signAccessToken(userId, privateKey, expireSeconds, keyId) {
  const header = { alg: 'RS256', typ: 'JWT', kid: keyId };
  const now = Math.floor(Date.now() / 1000);
  const payload = { sub: String(userId), tokenType: 'ACCESS', iat: now, exp: now + expireSeconds };
  const signingInput =
    `${base64url(Buffer.from(JSON.stringify(header)))}.${base64url(Buffer.from(JSON.stringify(payload)))}`;
  const signature = crypto.sign('RSA-SHA256', Buffer.from(signingInput), privateKey);
  return `${signingInput}.${base64url(signature)}`;
}

async function mockAdminLogin() {
  const res = await fetch(`${config.mockBaseUrl}/mock/admin/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ username: config.mockAdminUser, password: config.mockAdminPassword }),
  });
  if (!res.ok) throw new Error(`mock_broker admin 로그인 실패: ${res.status} ${await res.text()}`);
  return (await res.json()).adminToken;
}

async function generateTemplate(adminToken) {
  const res = await fetch(`${config.mockBaseUrl}/mock/admin/templates/generate`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-admin-token': adminToken },
    body: JSON.stringify({
      templateId: config.templateId,
      profileName: '부하테스트 표준 시나리오',
      orgCode: config.orgCode,
      orgName: config.orgName,
      days: config.tradeDays,
      prodCodes: config.prodCodes,
      // mock_account PK가 (profile_code, account_num) 복합키라 유저마다 profile_code로
      // 스코프되므로, 모든 유저가 같은 account_num을 재사용해도 충돌하지 않는다.
      accountNum: '9000000001',
    }),
  });
  if (!res.ok) throw new Error(`템플릿 생성 실패: ${res.status} ${await res.text()}`);
  const body = await res.json();
  console.log(`템플릿 생성 완료: ${body.templateId} (거래 ${body.tradeCount}건)`);
  return body.templateId;
}

async function createMockUser(adminToken, loginId, loginPassword, templateId) {
  const res = await fetch(`${config.mockBaseUrl}/mock/admin/users`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'x-admin-token': adminToken },
    body: JSON.stringify({ loginId, loginPassword, templateId }),
  });
  if (!res.ok) throw new Error(`${loginId} 생성 실패: ${res.status} ${await res.text()}`);
  return res.json();
}

// 동시성을 제한해서 items를 처리한다. mysql2 pool과 fetch 둘 다 커넥션/소켓을 무한정 열지
// 않도록, 그리고 mock_broker의 synchronized 임계구역 앞에 너무 많은 대기 스레드가 쌓이지
// 않도록 concurrency로 동시 in-flight 개수를 제한한다.
async function mapWithConcurrency(items, concurrency, worker) {
  const results = new Array(items.length);
  let next = 0;
  async function run() {
    for (;;) {
      const i = next++;
      if (i >= items.length) return;
      results[i] = await worker(items[i], i);
    }
  }
  await Promise.all(Array.from({ length: Math.min(concurrency, items.length) }, run));
  return results;
}

async function ensureBrokerProvider(conn, orgCode, orgName) {
  await conn.execute(
    'INSERT INTO broker_providers (broker_code, broker_name) VALUES (?, ?) ' +
      'ON DUPLICATE KEY UPDATE broker_name = VALUES(broker_name)',
    [orgCode, orgName],
  );
  const [rows] = await conn.execute('SELECT broker_id FROM broker_providers WHERE broker_code = ?', [orgCode]);
  return rows[0].broker_id;
}

async function ensureUser(conn, socialSubject, nickname) {
  await conn.execute(
    "INSERT INTO users (nickname, social_provider, social_subject) VALUES (?, 'KAKAO', ?) " +
      'ON DUPLICATE KEY UPDATE nickname = VALUES(nickname)',
    [nickname, socialSubject],
  );
  const [rows] = await conn.execute(
    "SELECT user_id FROM users WHERE social_provider = 'KAKAO' AND social_subject = ?",
    [socialSubject],
  );
  return rows[0].user_id;
}

// rule_json을 일부러 안 채운다 — PrincipleAdherenceAnalysisService.tryParseKnownRuleType()이
// rule_json 없이는 항상 null을 반환해 LLM 분류(classifyItem)로 폴백하고, 자유 텍스트라 대부분
// ABSTRACT로 분류되어 준수 채점(gradeItem)까지 이어진다 — 원칙 하나당 실제 LLM 호출 2회(분류+채점).
const SAMPLE_PRINCIPLE_TEXTS = [
  '한 종목의 비중이 전체 포트폴리오의 20%를 넘지 않도록 분산 투자한다.',
  '매수 전에는 반드시 그 기업의 최근 실적과 재무제표를 확인한다.',
  '단기 시세 변동에 흔들리지 않고 최소 6개월 이상 보유한다.',
  '손실이 커져도 감정적으로 물타기하지 않고 원래 투자 계획을 지킨다.',
  '분기 실적 발표 직전에는 신규 매수를 하지 않는다.',
];

// 유저당 principle_sets 1개(ACTIVE) + principle_set_items N개를 심는다. 이미 ACTIVE 세트가 있으면
// 건드리지 않는다 — uk_sets_user_active(user_id, active_flag)가 유저당 ACTIVE 1개만 허용해서
// (V8__create_investment_principle.sql) 재실행 시 중복 삽입을 막기 위함.
async function ensurePrincipleSet(conn, userId, count) {
  const [existing] = await conn.execute(
    "SELECT principle_set_id FROM principle_sets WHERE user_id = ? AND set_status = 'ACTIVE'",
    [userId],
  );
  if (existing.length > 0) {
    return;
  }
  const [result] = await conn.execute(
    "INSERT INTO principle_sets (user_id, version_no, set_status) VALUES (?, 1, 'ACTIVE')",
    [userId],
  );
  const principleSetId = result.insertId;
  for (let i = 0; i < count; i++) {
    const text = SAMPLE_PRINCIPLE_TEXTS[i % SAMPLE_PRINCIPLE_TEXTS.length];
    await conn.execute(
      'INSERT INTO principle_set_items (principle_set_id, principle_text, sort_order) VALUES (?, ?, ?)',
      [principleSetId, text, i + 1],
    );
  }
}

async function main() {
  const privateKey = crypto.createPrivateKey({
    key: Buffer.from(config.jwtPrivateKeyBase64, 'base64'),
    format: 'der',
    type: 'pkcs8',
  });
  const keyId = computeKeyId(privateKey);

  console.log(`mock_broker(${config.mockBaseUrl}) admin 로그인...`);
  const adminToken = await mockAdminLogin();

  console.log(`과거 시세 기반 템플릿 생성 (${config.tradeDays}일)...`);
  const templateId = await generateTemplate(adminToken);

  const pool = mysql.createPool({
    host: config.dbHost,
    port: config.dbPort,
    database: config.dbName,
    user: config.dbUser,
    password: config.dbPassword,
    connectionLimit: config.provisionConcurrency,
  });

  const brokerId = await ensureBrokerProvider(pool, config.orgCode, config.orgName);
  console.log(`broker_providers 반영: ${config.orgCode} -> brokerId=${brokerId}`);

  console.log(`${config.userCount}명 생성 중 (동시성 ${config.provisionConcurrency})...`);
  let completed = 0;
  const indices = Array.from({ length: config.userCount }, (_, idx) => idx + 1);
  const users = await mapWithConcurrency(indices, config.provisionConcurrency, async (i) => {
    const loginId = `${config.runTag}_${i}`;
    const loginPassword = `LoadTest!${i}A`;
    const socialSubject = `${config.runTag}-${i}`;

    await createMockUser(adminToken, loginId, loginPassword, templateId);
    const userId = await ensureUser(pool, socialSubject, `부하테스트유저${i}`);
    if (config.principlesPerUser > 0) {
      await ensurePrincipleSet(pool, userId, config.principlesPerUser);
    }
    const token = signAccessToken(userId, privateKey, config.jwtExpireSeconds, keyId);

    completed++;
    if (completed % 10 === 0 || completed === config.userCount) {
      console.log(`  ${completed}/${config.userCount} 완료 (최근: ${loginId} -> userId=${userId})`);
    }
    return { userId, token, brokerId, loginId, loginPassword };
  });

  await pool.end();

  const outDir = path.join(import.meta.dirname, 'fixtures');
  await fs.mkdir(outDir, { recursive: true });
  const outFile = path.join(outDir, 'users.json');
  await fs.writeFile(outFile, JSON.stringify(users, null, 2));
  console.log(`\n완료: ${users.length}명 -> ${outFile}`);
  console.log(`토큰 만료: ${config.jwtExpireSeconds}초 후 (JWT_EXPIRE_SECONDS로 조정 가능)`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
