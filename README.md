# Investory 부하테스트

투자일지 서비스 Investory의 핵심 API에 동시 부하를 걸어 병목을 찾고, 원인을 고친 뒤 다시 측정한 k6 프로젝트입니다.

**내 역할:** 테스트 환경과 시나리오 작성, 병목 분석, 백엔드·시뮬레이션 API 수정, 재측정

## 성과

| 대상 | 조건 | 지표 | 개선 전 | 개선 후 |
|---|---|---|---|---|
| 증권사 계좌 연동 | 동시 100명, GCP | 연동 p95 | 28.15s | **10.87s** |
| | | 재동기화 p95 | 19.77s | **4.29s** |
| | | DB 데드락 | 301건 | **0건** |
| 투자성향 분석 | 동시 1,000명, 로컬 | 요청 에러율 | 15.10% | **0%** |
| 시뮬레이션 실행 | 동시 50명, 로컬 | 성공률 | 0/50 | **50/50** |
| | | 제출 응답 p95 | 36.1s | **1.17s** |

GCP는 운영과 같은 사양의 격리 환경, 로컬은 11코어 Mac의 Docker 환경입니다. 데드락 301건은 아래 1번 조치 후 남아 있던 건수이고, 제출 응답은 작업 접수까지의 시간입니다.

## 문제 해결

### 서로 다른 계좌끼리 데드락이 나던 문제

같은 종목을 가진 계좌들이 동시에 연동하면 데드락이 발생했습니다. 원인은 두 가지였습니다.

1. **삭제 쿼리가 다른 계좌의 행까지 잠갔습니다.** `account_id` 컬럼과 `(account_id, security_id)` 인덱스를 추가해 잠금 범위를 해당 계좌로 좁혔고, 연동 p95가 28.15s에서 10.87s로 줄었습니다. ([PR #214](https://github.com/kb-investory/investory-backend/pull/214))
2. **INSERT끼리도 갭락 때문에 서로를 기다렸습니다.** `SHOW ENGINE INNODB STATUS`로 원인을 확인하고, 쓰기만 하는 이 트랜잭션의 격리 수준을 `READ_COMMITTED`로 낮춰 남은 데드락을 없앴습니다. ([PR #215](https://github.com/kb-investory/investory-backend/pull/215))

### 1,000명이 몰리면 분석 요청이 실패하던 문제

스레드풀이 가득 찼을 때 예외가 요청까지 전파되던 문제를 고치고, 9~13초 걸리던 동기 처리를 202 응답 + 폴링 방식으로 바꿨습니다. ([이슈 #207](https://github.com/kb-investory/investory-backend/issues/207), [PR #209](https://github.com/kb-investory/investory-backend/pull/209))

### 50명만 몰려도 시뮬레이션이 전부 실패하던 문제

DB 커넥션 풀을 도입하고 CPU 연산 전에 커넥션을 반납하게 했습니다. 이후 남은 지연이 Python GIL 경합임을 확인하고, 무거운 연산을 비동기 job으로 분리했습니다. ([PR #33](https://github.com/kb-investory/investory-simulation-api/pull/33), [이슈 #32](https://github.com/kb-investory/investory-simulation-api/issues/32), [PR #36](https://github.com/kb-investory/investory-simulation-api/pull/36))

## 구성

| 경로 | 내용 |
|---|---|
| `scenarios/` | k6 시나리오: 계좌 연동, 성향 분석, 시뮬레이션 |
| `local-env/` | Docker 기반 로컬 테스트 환경 |
| `terraform/`, `remote-env/` | GCP 테스트 환경 생성과 배포·실행 스크립트 |
| `provision.mjs` | 테스트 계정, 거래 이력, 인증 토큰 생성 |

## 실행

```bash
npm install
npm run test:all    # 로컬 환경 구성부터 계좌 연동·성향 분석 테스트까지 실행
```

백엔드 등 다른 Investory 프로젝트가 같은 상위 폴더에 있어야 합니다. 사전 준비와 GCP 실행 방법, 주의사항은 [실행 가이드](docs/GUIDE.md)에 있습니다.

## 남은 과제

- 계좌 연동 p95(10.87s)를 목표인 3초까지 줄이기 위한 DB 왕복 횟수 축소
- 성향 분석의 [N+1 쿼리 수정](https://github.com/kb-investory/investory-backend/pull/211) 후 1,000명 재측정 (수정 전 완료 p95 36.3s)
- 시뮬레이션 데이터 로딩의 GIL 경합 완화
