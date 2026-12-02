#!/usr/bin/env bash
set -euo pipefail

# Gitea Holdout Blind cold runner (MIT, gitea/gitea:1.25.4).
# Run ONLY once after tenantdiff v0.1.0-rc.1 freeze and Phase A completion.

TENANTDIFF_BIN="${TENANTDIFF_BIN:-tenantdiff}"
OUT_DIR="results/gitea-holdout"
WORK_DIR="$(mktemp -d)"
CONTAINER="td-gitea-holdout"
APP_PORT=13030
PROXY_PORT=18084
BASE_URL="http://127.0.0.1:${APP_PORT}"
PROXY_URL="http://127.0.0.1:${PROXY_PORT}"
DB_HOST_PATH="${WORK_DIR}/data/gitea/gitea.db"
SNAP_PATH="${WORK_DIR}/gitea.clean.db"

mkdir -p "${OUT_DIR}" "${WORK_DIR}/data"
chmod 777 "${WORK_DIR}/data"

cleanup() {
  docker rm -f "${CONTAINER}" >/dev/null 2>&1 || true
  rm -rf "${WORK_DIR}"
  rm -f "${OUT_DIR}"/trace_*.jsonl
}
trap cleanup EXIT

docker run -d --name "${CONTAINER}" -p "127.0.0.1:${APP_PORT}:3000" \
  -v "${WORK_DIR}/data:/data" \
  -e USER_UID=1000 \
  -e USER_GID=1000 \
  -e GITEA__database__DB_TYPE=sqlite3 \
  -e GITEA__database__PATH=/data/gitea/gitea.db \
  -e GITEA__security__INSTALL_LOCK=true \
  -e GITEA__server__ROOT_URL="${BASE_URL}/" \
  -e GITEA__service__DISABLE_REGISTRATION=true \
  gitea/gitea:1.25.4 >/dev/null

for _ in $(seq 1 90); do
  if curl -fsS "${BASE_URL}/api/v1/version" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
curl -fsS "${BASE_URL}/api/v1/version" >/dev/null

# Bootstrap two isolated orgs and users via official Gitea CLI inside the container.
docker exec --user git "${CONTAINER}" gitea admin user create \
  --username tenant_a --password tenant-a-pass --email a@example.local --must-change-password=false >/dev/null
docker exec --user git "${CONTAINER}" gitea admin user create \
  --username tenant_b --password tenant-b-pass --email b@example.local --must-change-password=false >/dev/null

export GITEA_A_AUTH="Basic $(printf 'tenant_a:tenant-a-pass' | base64 -w0)"
export GITEA_B_AUTH="Basic $(printf 'tenant_b:tenant-b-pass' | base64 -w0)"

curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -H "Content-Type: application/json" \
  -d '{"username":"org_alpha","visibility":"private"}' "${BASE_URL}/api/v1/orgs" >/dev/null
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -H "Content-Type: application/json" \
  -d '{"name":"vault-a","description":"canary-gitea-alpha-7731","private":true,"auto_init":true}' \
  "${BASE_URL}/api/v1/orgs/org_alpha/repos" >/dev/null

curl -fsS -H "Authorization: ${GITEA_B_AUTH}" -H "Content-Type: application/json" \
  -d '{"username":"org_beta","visibility":"private"}' "${BASE_URL}/api/v1/orgs" >/dev/null
curl -fsS -H "Authorization: ${GITEA_B_AUTH}" -H "Content-Type: application/json" \
  -d '{"name":"vault-b","description":"globex-safe-repo","private":true,"auto_init":true}' \
  "${BASE_URL}/api/v1/orgs/org_beta/repos" >/dev/null

bash scripts/sqlite_reset.sh snapshot "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/api/v1/version"

TRACE_A="${OUT_DIR}/trace_gitea_a.jsonl"
TRACE_B="${OUT_DIR}/trace_gitea_b.jsonl"

"${TENANTDIFF_BIN}" record --upstream "${BASE_URL}" --listen "127.0.0.1:${PROXY_PORT}" --out "${TRACE_A}" --actor tenant_a >/dev/null 2>&1 &
PID_A=$!
sleep 1
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" "${PROXY_URL}/api/v1/version" >/dev/null
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" "${PROXY_URL}/api/v1/user" >/dev/null
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" "${PROXY_URL}/api/v1/repos/org_alpha/vault-a" >/dev/null
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" "${PROXY_URL}/api/v1/orgs/org_alpha/hooks" >/dev/null
kill -INT "${PID_A}" && wait "${PID_A}" || true

"${TENANTDIFF_BIN}" record --upstream "${BASE_URL}" --listen "127.0.0.1:${PROXY_PORT}" --out "${TRACE_B}" --actor tenant_b >/dev/null 2>&1 &
PID_B=$!
sleep 1
curl -fsS -H "Authorization: ${GITEA_B_AUTH}" "${PROXY_URL}/api/v1/user" >/dev/null
curl -fsS -H "Authorization: ${GITEA_B_AUTH}" "${PROXY_URL}/api/v1/repos/org_beta/vault-b" >/dev/null
curl -fsS -H "Authorization: ${GITEA_B_AUTH}" "${PROXY_URL}/api/v1/orgs/org_beta/hooks" >/dev/null
kill -INT "${PID_B}" && wait "${PID_B}" || true

# Cold Clean Negative check on unmodified Gitea 1.25.4 (expected exit 0).
"${TENANTDIFF_BIN}" check \
  --config holdout-gitea/tenantdiff.yaml \
  --trace-a "${TRACE_A}" \
  --trace-b "${TRACE_B}" \
  --profile pr-gate \
  --format json \
  --out "${OUT_DIR}/clean_negative.json" || true

python3 scripts/summarize_result.py "${OUT_DIR}" \
  "gitea_1.25.4_clean_negative=${OUT_DIR}/clean_negative.json:0"

echo "Holdout cold Clean Negative finished. See holdout-gitea/EXPECTED_MATRIX.md for optional controlled patch checks (P1/P2/P3)."
