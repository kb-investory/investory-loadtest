#!/usr/bin/env bash
# loadtest/terraform의 apply 결과를 읽어 나머지 remote-env 스크립트가 쓸 변수로 export한다.
# 이 파일은 직접 실행하지 않고 다른 스크립트가 source한다.
set -euo pipefail

BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TF_DIR="$BASE/loadtest/terraform"

if [ ! -f "$TF_DIR/terraform.tfstate" ]; then
  echo "loadtest/terraform가 apply된 상태가 아닙니다. 먼저 terraform apply부터 하세요." >&2
  exit 1
fi

_tf_out() { (cd "$TF_DIR" && terraform output -raw "$1"); }

export PROJECT="kbinvestory"
export ZONE_APP="asia-northeast3-c"
export ZONE_MOCK="asia-northeast3-b"

export MAIN_API_IP; MAIN_API_IP="$(_tf_out main_api_internal_ip)"
export SIM_API_IP; SIM_API_IP="$(_tf_out sim_api_internal_ip)"
export MOCK_BROKER_IP; MOCK_BROKER_IP="$(_tf_out mock_broker_internal_ip)"

export DB_HOST; DB_HOST="$(_tf_out db_public_ip)"
export DB_NAME; DB_NAME="$(_tf_out db_name)"
export DB_USER; DB_USER="$(_tf_out db_user)"
export DB_PASSWORD; DB_PASSWORD="$(_tf_out db_password)"

export GHCR_USER; GHCR_USER="$(gh api user -q .login)"
export GHCR_TOKEN; GHCR_TOKEN="$(gh auth token)"

# gcloud compute ssh/scp --tunnel-through-iap 래퍼. 전부 IAP 전용(외부 IP 없음)이라 매번
# --tunnel-through-iap을 붙여야 한다 — 잊기 쉬워서 함수로 고정해둔다.
remote_exec() {
  local instance="$1" zone="$2"; shift 2
  gcloud compute ssh "$instance" --project="$PROJECT" --zone="$zone" --tunnel-through-iap --command="$*"
}

remote_copy() {
  local local_path="$1" instance="$2" zone="$3" remote_path="$4"
  gcloud compute scp "$local_path" "${instance}:${remote_path}" \
    --project="$PROJECT" --zone="$zone" --tunnel-through-iap
}
