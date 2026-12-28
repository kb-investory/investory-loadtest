# loadtest/terraform

프로덕션과 동일 스펙(VM 머신타입, Cloud SQL 티어)으로 격리된 부하테스트 환경을 구성한다.
실제 프로덕션 인프라 Terraform(비공개)과는 완전히 별도 state — 서로 절대 안 섞인다.

## 만드는 것

- VM 3대, 전부 외부 IP 없음(IAP 전용, `enable-oslogin=TRUE`로 처음부터 켜서 생성):
  - `loadtest-api-main-server` (e2-medium, `investory-api-main-server`와 동일 스펙)
  - `loadtest-api-simulation-server` (e2-medium, `investory-api-simulation-server`와 동일 스펙)
  - `loadtest-mock-server` (e2-small, `investory-mock-server`와 동일 스펙)
- `loadtest-k6-runner` (e2-medium) — k6 + Node.js + mysql client 설치됨. 같은 VPC 안에서 부하를
  쏘기 때문에 테스터의 집 인터넷 경로가 결과에 안 섞인다.
- Cloud SQL `investory-mysql-db-loadtest` — 프로덕션 `investory-mysql-db`와 동일 티어
  (`db-perf-optimized-N-8`, ENTERPRISE_PLUS, MySQL 8.4, 100GB PD_SSD, data cache 활성화).
  **일부러 짧게 살고 죽는 걸 전제로 설계함** — 공개 IP + `0.0.0.0/0`,
  백업 비활성화. 오래 켜둘 거면 Private Service Access로 바꿀 것.
- 의도적으로 뺀 것: 로드밸런서. k6는 각 VM의 **내부 IP로 직접** 요청을 보낸다 — 지금 조사 중인
  병목(Tomcat maxThreads, HikariCP, 배치 스케줄러)은 전부 앱/DB 계층 문제라, LB를 더해봐야
  신호만 흐려진다. LB 자체 동작은 이미 별도로 검증됨.

## ⚠️ 비용 주의

`db-perf-optimized-N-8`는 저렴한 티어가 아니다. **테스트 끝나면 반드시 `terraform destroy`.**
Cloud SQL 인스턴스 생성/삭제는 각각 5~10분 정도 걸린다.

## 사용 순서

```bash
cd loadtest/terraform
terraform init
terraform plan -out=tfplan
terraform apply "tfplan"
```

apply 끝나면 output으로 각 VM 내부 IP, SSH 명령어, DB 접속 정보(비밀번호는 `terraform output -raw db_password`)가 나온다.

**1) DB 마이그레이션 + 시딩, 앱 배포** — `../remote-env/`가 이걸 전부 자동화한다
(Flyway → seed_securities → mock_broker → backend → simulation-api, GHCR 이미지 pull 방식).
gcloud/gh 인증이 이미 돼있는 셸에서:

```bash
cd ../remote-env
./deploy-all.sh                 # 전부 순서대로
# 또는 단계별로:
./migrate-db.sh
./deploy-mock-broker.sh
./deploy-backend.sh             # LLM_ENABLED=true로 LLM 포함 테스트 가능
./deploy-simulation-api.sh      # OPENAI_API_KEY=xxx로 LLM 포함 테스트 가능
```

각 스크립트는 `terraform output`을 직접 읽어서 IP/DB 정보를 가져오므로, 이 디렉터리에서 apply가
끝난 상태여야 동작한다.

**2) 모니터링 (선택)** — `./deploy-observability.sh`로 Grafana/InfluxDB를 `loadtest-k6-runner`에
올리고, `./tunnel.sh`(전용 터미널 탭에서 계속 열어둠)로 `http://localhost:3000` 브라우저 접속.
DB 쿼리/락은 Cloud SQL Query Insights(Console, 자동 수집), VM CPU는 Cloud Monitoring(에이전트
불필요, 자동 수집)에서 확인. 컨테이너 로그/자원은 `./logs.sh`, `./stats.sh`.

**3) provisioning + k6 실행**

```bash
./provision.sh               # USER_COUNT=200 처럼 조정 가능
./run-k6.sh broker-sync.js
./run-k6.sh tendency-analysis.js
```

**4) 정리**

```bash
terraform destroy
```
