# 부하테스트 실행 가이드

> 프로젝트 소개와 성과는 [README](../README.md)를 참고하세요.

kbinvestory-backend의 두 시나리오에 대한 k6 부하테스트 프로젝트.

1. 많은 계정이 동시에 증권사 계좌 연동/동기화를 진행하는 경우
2. 많은 계정이 동시에 성향분석 요청을 진행하는 경우

`backend`와 `mock_broker` 두 레포에 걸쳐 있어서 특정 서비스 레포에 속하지 않고, `seed_securities`와
같은 컨벤션으로 최상위 sibling 프로젝트로 뺐다.

## 실행 환경 두 가지

- **`local-env/`** — 맥북 로컬 Docker에서 격리 환경을 띄워서 빠르게 반복 테스트. 아래 "사전 요구사항"부터가 이 경로.
- **`remote-env/`** — 프로덕션과 동일 스펙(VM 머신타입, Cloud SQL 티어)의 GCP 인프라(`terraform/`)에
  실제로 배포해서 테스트. 로컬 Docker Desktop의 CPU/메모리 제약이나 홈 인터넷 경로가 결과에 안 섞이는 게 장점 —
  단, Cloud SQL 티어가 비싸서 테스트 끝나면 반드시 `terraform destroy`. 사용법은
  [`terraform/README.md`](../terraform/README.md)와
  `remote-env/deploy-all.sh` 참고.

## 사전 요구사항 (local-env)

- Docker (macOS Docker Desktop 기준 — `host.docker.internal`을 별도 설정 없이 씀)
- Node.js 18+
- k6 (`brew install k6`)
- Python 3 (`seed_securities` 실행용 — `local-env/up.sh`가 `.venv`를 알아서 만들고 의존성을 설치함)
- 이 레포와 같은 부모 디렉터리 아래 `backend`, `mock_broker`, `db_migrations`, `seed_securities`가
  sibling으로 존재 (스크립트가 이 디렉터리명을 그대로 쓰므로, 이 레포도 `loadtest`라는 이름으로 clone할 것)
- `backend/.env`, `mock_broker/.env`가 이미 채워져 있을 것 (JWT_PRIVATE_KEY, MOCKBROKER_ADMIN_USER/PASSWORD 등)

## 안전 설계: 기존 .env를 건드리지 않는다

`backend/.env`, `mock_broker/.env`, `db_migrations/.env`는 전부 팀이 공유하는 GCP DB를
가리키는 실제 설정이다. 이 프로젝트의 모든 스크립트는 그 파일들을
**절대 수정하지 않는다**:

- `db_migrations`: `.env`를 읽는 `MigrateCli` 대신 Flyway 공식 Docker 이미지로 로컬 DB를 직접 지정
- `mock_broker`: `docker-compose.override.yml`로 `DB_*` 키만 오버라이드 (`environment:`가
  `env_file:`보다 우선 적용됨을 이용 — 원본 `.env`는 그대로 읽히되 이 키들만 덮어써짐)
- `backend`: `--env-file`로 원본 `.env`(JWT 키, OAuth 시크릿 등)는 그대로 읽되, `-e`로 로컬
  격리에 필요한 몇 개 키(`MYSQL_HOST` 등)만 덮어씀
- provisioning: `.env`를 통째로 source하지 않고 필요한 값 3개(JWT 개인키, mock_broker 관리자
  계정)만 뽑아 씀 — mock_broker의 실제 `DB_HOST`(공유 GCP)가 그대로 새어 들어가는 사고 방지

## 프로젝트 구조

```
loadtest/
├── package.json
├── provision.mjs                    # mock_broker 계정+거래이력 생성 -> broker_providers/users
│                                     # 시딩 -> JWT 발급 -> fixtures/users.json 출력
├── fixtures/                        # provision.mjs 결과물 (gitignore됨, JWT/비밀번호 포함)
├── scenarios/
│   ├── broker-sync.js               # 시나리오 1: 동시 연동 + 재동기화
│   ├── tendency-analysis.js         # 시나리오 2: 동시 성향분석 (setup에서 선행 연동)
│   └── simulation-scenario.js       # 시나리오 3: 동시 시뮬레이션 실행 (investory-simulation-api 대상)
├── terraform/                       # remote-env용 GCP 인프라 (VM 4대 + Cloud SQL)
├── remote-env/                      # terraform으로 만든 환경에 배포/실행하는 스크립트
└── local-env/
    ├── up.sh                        # mysql-local -> Flyway -> mock_broker 로컬 기동
    ├── run-backend.sh               # backend WAR 빌드 -> Docker 실행
    ├── down.sh                      # 정리 (DB 볼륨은 보존)
    ├── provision.sh                 # provision.mjs 실행 래퍼
    └── mock-broker.override.yml     # mock_broker DB_* 오버라이드
```

## 실행

**한 번에 다 돌리기 (권장)** — 볼륨 wipe부터 k6 시나리오 2개까지 순서대로 실행하고 마지막에
PASS/FAIL 요약을 보여준다. 지금까지 겪은 실수(볼륨 안 지우고 재실행, 순서 헷갈림 등)가
반복되지 않도록 기본값을 전부 안전한 쪽으로 맞춰뒀다.

```bash
npm install
npm run test:all                     # 기본값: 100명, 볼륨 wipe, LLM_ENABLED=false
USER_COUNT=200 npm run test:all      # 규모 조정
WIPE=false npm run test:all          # 볼륨 유지 (k6 스크립트만 고칠 때 빠른 반복용)
LLM_ENABLED=true npm run test:all    # LLM 포함 종단테스트 (비용/요율제한 주의, USER_COUNT도 낮출 것)
GRAFANA=true npm run test:all        # InfluxDB+Grafana 자동 기동 + k6 지표를 거기로 흘려보냄
```

`test:all`은 backend를 막 띄운 직후 곧바로 큰 부하를 쏘면 JIT/커넥션풀이 덜 데워진 상태라
"connection reset"이 나던 문제(2026-08-23 실제로 겪음, 아래 주의사항 참고)를 막기 위해 k6
시나리오 실행 전에 가벼운 워밍업 요청(기본 30건, 읽기 전용)을 자동으로 끼워넣는다.

**단계별로 따로 돌리기** — 특정 단계만 다시 하고 싶을 때:

```bash
npm run env:up           # mysql-local + Flyway(V1~V18) + mock_broker + securities 마스터 로컬 기동
npm run provision        # 계정 생성 + JWT 발급 (USER_COUNT 기본 100)
npm run backend:run      # backend를 로컬 격리 환경으로 기동 (LLM_ENABLED=false 기본)
npm run k6:broker-sync   # 시나리오 1
npm run k6:tendency      # 시나리오 2
npm run env:down         # 정리 (mysql-local 볼륨은 유지)
npm run env:down:wipe    # 정리 + 볼륨까지 삭제
```

## 환경변수

**provision (`npm run provision`, 대부분 `local-env/provision.sh`가 `.env`에서 자동으로 채움)**

| 변수 | 기본값 | 설명 |
| --- | --- | --- |
| `USER_COUNT` | 50 | 생성할 테스트 계정 수 |
| `TRADE_DAYS` | 90 | 거래이력 생성 기간 |
| `RUN_TAG` | loadtest | loginId/social_subject 접두어. 재실행해서 계정을 새로 늘리고 싶으면 바꾼다 |
| `ORG_CODE` / `ORG_NAME` | L9990001A / 부하테스트증권(모의) | mock_broker에 만들 증권사 코드 |
| `PROD_CODES` | KOSPI 시총 상위 20 + KOSDAQ 상위 10 (30종목) | 실시세를 가져올 종목 코드 (콤마 구분). **`seed_securities`가 실제로 심은 종목과 반드시 일치해야 함** — 안 맞으면 그 종목의 거래는 backend에서 "알 수 없는 종목코드"로 조용히 스킵됨 (아래 주의사항 참고) |
| `JWT_EXPIRE_SECONDS` | 14400 (4시간) | 발급 토큰 만료 시간 — 테스트가 더 길면 늘릴 것 |

**backend 기동 (`npm run backend:run`)**

| 변수 | 기본값 | 설명 |
| --- | --- | --- |
| `LLM_ENABLED` | false | true면 시나리오 2가 실제 OpenAI를 호출함 (비용/요율제한 주의, VU 수를 훨씬 낮출 것) |
| `HOST_PORT` | 8080 | backend를 노출할 호스트 포트 |
| `SKIP_TESTS` | false | true면 WAR 빌드 시 단위테스트 생략 (빠른 반복용) |

**k6 시나리오**

| 변수 | 기본값 |
| --- | --- |
| `BASE_URL` | http://localhost:8080 |

## 결과 확인하는 법

**1) k6 결과 화면** — 각 스텝(`connect`/`resync`/`analyze`)마다 threshold(에러율<1%, p95<3초)가
걸려 있어 통과/실패가 자동으로 나온다. 실패하면 k6 프로세스도 0이 아닌 코드로 종료된다.
`http_req_duration{step:...}` 분포에서 p50은 그대로인데 p95/max만 튀면 어딘가 큐잉/경합이
시작된 신호(DB 커넥션 풀 대기 등).

**2) 테스트 도는 동안 별도 터미널에서 backend 관찰**

```bash
docker logs -f kbinvestory-backend-loadtest    # 예외/에러 실시간
docker stats kbinvestory-backend-loadtest      # CPU/메모리 포화 여부
```

`backend:run`이 실행하는 컨테이너는 HikariCP 풀 상태(DEBUG 로그)를 기본으로 켠 채 뜬다
(`local-env/hikari-debug-logback.xml`, `CATALINA_OPTS`로 주입 — `backend/logback.xml`은 안 건드림).
HikariCP 내부 Housekeeper가 기본 30초 주기로 `total=.../active=.../idle=.../waiting=...` 형태의
풀 상태를 찍는다 — `waiting`이 0보다 자주 찍히면 커넥션 풀(기본값 10,
`DatabaseConfig`에 명시값 없음)이 병목이라는 신호다. 시작 로그에서 `HikariConfig` 라인을 보면
실제 적용된 `maximumPoolSize`도 확인할 수 있다.

```bash
docker logs -f kbinvestory-backend-loadtest | grep -i hikari
```

**3) 끝난 뒤 DB로 교차 확인 (선택)** — HTTP 응답만으론 안 보이는, 내부적으로 FAILED 처리된
배치가 있는지:

```sql
SELECT sync_status, COUNT(*) FROM account_sync_batches GROUP BY sync_status;
```

**4) Grafana로 실시간/시계열로 보기 (선택)** — 터미널 요약 대신 브라우저에서 차트로 보고
싶거나, 여러 번 돌린 결과를 비교하고 싶을 때. backend/mock_broker/mysql-local과는 완전히
별개 스택이라 독립적으로 올리고 내릴 수 있다.

```bash
npm run observability:up       # InfluxDB(8086) + Grafana(3000) 로컬 기동
npm run k6:broker-sync:grafana # k6가 InfluxDB로 지표를 흘려보내며 실행
npm run k6:tendency:grafana
```

그다음 브라우저로 `http://localhost:3000` 접속(익명 접속, 로그인 없음 — 로컬 전용이라 인증
생략해둠). InfluxDB 데이터소스는 자동 등록되어 있으니, `Dashboards → New → Import`에서
공식 k6 대시보드 ID `2587`을 입력하고 데이터소스로 `k6-influxdb`를 선택하면 요청량·레이턴시·
에러율이 시계열 차트로 뜬다.

정리: `npm run observability:down` (데이터는 볼륨에 남아 재기동 시 유지됨).

## 알려진 주의사항

- **콜드스타트 직후 100 VU를 몰아치면 "connection reset by peer"가 난다 (2026-08-23 실제로
  겪은 문제, `test:all`에서 이미 대응됨)**: backend를 막 띄운 직후 곧바로 부하를 쏘면 일부
  요청이 status 0(응답 자체를 못 받음)으로 끊긴다. backend 애플리케이션 로그엔 이 리셋에 대한
  흔적이 전혀 없고, DB를 보면 실제로는 요청이 전부 처리돼 있었다 — 즉 서버는 일을 다 했는데
  응답이 클라이언트한테 돌아오는 길에 끊긴 것. 워밍업된(이미 트래픽을 좀 받아본) backend에
  똑같은 부하를 다시 쏘면 에러 0%로 재현되지 않는다 — 콜드스타트 아티팩트였다. `run-all.sh`가
  k6 시나리오 실행 전에 읽기 전용 워밍업 요청(기본 30건, `WARMUP_REQUESTS`로 조정)을 자동으로
  끼워넣어 이 노이즈를 없앤다. `k6:broker-sync`/`k6:tendency`를 backend 기동 직후 바로 단독
  실행하면 이 문제가 다시 나타날 수 있음 — 그럴 땐 수동으로 몇 번 warm-up 요청을 먼저 날리거나
  잠깐 기다린 뒤 돌릴 것.
- **거래가 0건 적재될 수 있다 — `seed_securities`는 필수다 (2026-08-23 실제로 겪은 문제)**:
  mock_broker의 시나리오 생성(`/mock/admin/templates/generate`)은 backend의 `securities`
  테이블을 전혀 안 보고 네이버에서 직접 시세를 끌어오지만, backend가 그 거래를 실제로
  `trades` 테이블에 적재하려면 `TradeIngestionService.ingestTrades` ->
  `MarketDataPort.resolveByCodes`가 **backend 자체 `securities` 테이블**로 종목코드를
  해석해야 한다. 못 찾으면 예외 없이 "알 수 없는 종목코드"로 조용히 스킵되고,
  `account_sync_batches.sync_status`는 그대로 `SUCCESS`로 남는다 — API 응답의
  `insertedTradeCount`/`skippedTradeCount`를 직접 봐야만 드러난다. `up.sh`가 이제 마지막 단계로
  `seed_securities`를 돌리고, `provision.mjs`의 `PROD_CODES` 기본값도 그 결과(KOSPI 시총 상위
  20 + KOSDAQ 상위 10)와 같은 30개로 맞춰뒀다 — `PROD_CODES`를 직접 바꿀 때는 반드시
  `seed_securities` 실행 로그에 찍힌 종목 목록과 대조할 것.
- **재실행 시 409**: 같은 fixture로 `broker-sync.js`를 이미 돌렸다면 `tendency-analysis.js`의
  setup()에서 "이미 연동된 증권사"(`BRK_002`, 409)가 나는 게 정상이다 — 실패가 아니라 준비 완료
  상태로 처리하고 넘어간다. 계정을 완전히 새로 만들고 싶으면 `RUN_TAG`를 바꿔 provision을 다시
  돌린다.
- **backend 로그의 `SecurityMstInitializer` 에러**: `market` 도메인이 시작 시 KOSPI/KOSDAQ
  종목마스터 파일을 로컬에서 못 찾아 나는 에러다. 이번 두 시나리오(broker/tendency)와 무관한
  기존 이슈이니 무시해도 된다.
- **`LLM_ENABLED=true`로 돌릴 때**: 시나리오 2의 `http_req_duration` threshold(p95<3초)는
  `LLM_ENABLED=false` 기준이다. LLM 포함 종단테스트는 이 값을 완화하고, OpenAI 비용/요율제한을
  고려해 VU 수를 훨씬 낮게 잡을 것. 또한 `tendencyLlmExecutor`(core5/max10)가 LLM 켜진 상태에서는
  먼저 병목이 될 수 있다.
- **DB 볼륨**: `npm run env:down`은 `mysql-local` 볼륨을 지우지 않는다(재실행 시 스키마/데이터
  유지). provisioning을 여러 번 돌려 loginId/social_subject가 겹쳐 막히면
  `npm run env:down:wipe`로 볼륨까지 지우고 `env:up`부터 다시 시작한다.
- **`connect` 스텝의 p95 급증은 backend가 아니라 mock_broker의 bcrypt 인증 때문일 가능성이
  높다 (관찰됨, 2026-08-23, 50 VU)**: 50명 동시 최초 연동에서 `http_req_duration{step:connect}`
  p95가 5.25s까지 튀었는데, 이미 인증된 커넥션을 재사용하는 `resync`는 108ms로 정상이었다.
  mock_broker `AuthController`가 연동마다 `BCryptPasswordEncoder.matches()`로 비밀번호를
  검증하는데(CPU 바운드, 의도적으로 느림), 이게 컨테이너 CPU를 두고 경합하는 것으로 보인다 —
  backend의 fetch/write 분리 구조 자체는 정상 동작(에러 0%). mock_broker는 테스트용 목서버라
  이 병목이 실제 서비스 용량과는 무관할 수 있음 — 근본원인 확정이나 완화는 보류 상태, 필요해지면
  `docker stats mock_broker-app-1`로 CPU 포화를 직접 확인하거나
  `local-env/mock-broker.override.yml`에 `cpus:` 제한을 조정해볼 것.

## 완전 정리

```bash
npm run env:down
docker rm -f kbinvestory-backend-loadtest
```
