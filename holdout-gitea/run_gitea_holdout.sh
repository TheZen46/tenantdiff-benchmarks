#!/usr/bin/env bash
set -euo pipefail

# Gitea runner (MIT, unmodified official gitea/gitea:1.25.4).
# Clean Negative + controlled REST API RBAC misconfigurations P1/P2/P3 using SQLite snapshot resets.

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
chmod 755 "${WORK_DIR}"
chmod 777 "${WORK_DIR}/data"

cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "=== Gitea failure diagnostics (exit=$rc) ===" >&2
    docker ps -a --filter "name=${CONTAINER}" >&2 || true
    docker logs --tail 80 "${CONTAINER}" >&2 || true
  fi
  docker rm -f "${CONTAINER}" >/dev/null 2>&1 || true
  rm -rf "${WORK_DIR}" 2>/dev/null || sudo rm -rf "${WORK_DIR}" || true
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
  if [ "$(docker inspect -f '{{.State.Running}}' "${CONTAINER}" 2>/dev/null || echo false)" != "true" ]; then
    echo "ERROR: ${CONTAINER} stopped during startup" >&2
    exit 1
  fi
  sleep 2
done
curl -fsS "${BASE_URL}/api/v1/version" >/dev/null

# Bootstrap two isolated orgs, private repos, and repo labels via official Gitea CLI + API.
docker exec --user git "${CONTAINER}" gitea admin user create \
  --username tenant_a --password tenant-a-pass --email a@example.com --must-change-password=false >/dev/null
docker exec --user git "${CONTAINER}" gitea admin user create \
  --username tenant_b --password tenant-b-pass --email b@example.com --must-change-password=false >/dev/null

export GITEA_A_AUTH="Basic $(printf 'tenant_a:tenant-a-pass' | base64 -w0)"
export GITEA_B_AUTH="Basic $(printf 'tenant_b:tenant-b-pass' | base64 -w0)"

curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -H "Content-Type: application/json" \
  -d '{"username":"org_alpha","visibility":"private"}' "${BASE_URL}/api/v1/orgs" >/dev/null
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -H "Content-Type: application/json" \
  -d '{"name":"vault-a","description":"canary-gitea-alpha-7731","private":true,"auto_init":true}' \
  "${BASE_URL}/api/v1/orgs/org_alpha/repos" >/dev/null
LABEL_A_ID=$(curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -H "Content-Type: application/json" \
  -d '{"name":"alpha-sec-label","color":"#00aabb","description":"alpha-label-note"}' \
  "${BASE_URL}/api/v1/repos/org_alpha/vault-a/labels" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
OWNERS_TEAM_A_ID=$(curl -fsS -H "Authorization: ${GITEA_A_AUTH}" \
  "${BASE_URL}/api/v1/orgs/org_alpha/teams" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')

curl -fsS -H "Authorization: ${GITEA_B_AUTH}" -H "Content-Type: application/json" \
  -d '{"username":"org_beta","visibility":"private"}' "${BASE_URL}/api/v1/orgs" >/dev/null
curl -fsS -H "Authorization: ${GITEA_B_AUTH}" -H "Content-Type: application/json" \
  -d '{"name":"vault-b","description":"globex-safe-repo","private":true,"auto_init":true}' \
  "${BASE_URL}/api/v1/orgs/org_beta/repos" >/dev/null
LABEL_B_ID=$(curl -fsS -H "Authorization: ${GITEA_B_AUTH}" -H "Content-Type: application/json" \
  -d '{"name":"beta-sec-label","color":"#bbccdd","description":"beta-label-note"}' \
  "${BASE_URL}/api/v1/repos/org_beta/vault-b/labels" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')

bash scripts/sqlite_reset.sh snapshot "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/api/v1/version"

TRACE_A="${OUT_DIR}/trace_gitea_a.jsonl"
TRACE_B="${OUT_DIR}/trace_gitea_b.jsonl"

# Record expanded Gitea REST /api/v1/ Trace A (17 endpoints, including 3 empty lists + 1 paired PATCH).
"${TENANTDIFF_BIN}" record --upstream "${BASE_URL}" --listen "127.0.0.1:${PROXY_PORT}" --out "${TRACE_A}" --actor tenant_a >/dev/null 2>&1 &
PID_A=$!
sleep 1
for ep in \
  "/api/v1/version" \
  "/api/v1/settings/api" \
  "/api/v1/user" \
  "/api/v1/user/orgs" \
  "/api/v1/user/repos" \
  "/api/v1/user/emails" \
  "/api/v1/orgs/org_alpha" \
  "/api/v1/orgs/org_alpha/repos" \
  "/api/v1/orgs/org_alpha/teams" \
  "/api/v1/orgs/org_alpha/hooks" \
  "/api/v1/repos/org_alpha/vault-a" \
  "/api/v1/repos/org_alpha/vault-a/branches" \
  "/api/v1/repos/org_alpha/vault-a/labels" \
  "/api/v1/repos/org_alpha/vault-a/labels/${LABEL_A_ID}" \
  "/api/v1/repos/org_alpha/vault-a/issues" \
  "/api/v1/repos/org_alpha/vault-a/milestones"
do
  curl -fsS -H "Authorization: ${GITEA_A_AUTH}" "${PROXY_URL}${ep}" >/dev/null
done
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -X PATCH -H "Content-Type: application/json" \
  -d '{"description":"alpha-label-note"}' \
  "${PROXY_URL}/api/v1/repos/org_alpha/vault-a/labels/${LABEL_A_ID}" >/dev/null
kill -INT "${PID_A}" && wait "${PID_A}" || true

# Record Trace B on peer org/repo/label endpoints.
"${TENANTDIFF_BIN}" record --upstream "${BASE_URL}" --listen "127.0.0.1:${PROXY_PORT}" --out "${TRACE_B}" --actor tenant_b >/dev/null 2>&1 &
PID_B=$!
sleep 1
for ep in \
  "/api/v1/version" \
  "/api/v1/settings/api" \
  "/api/v1/user" \
  "/api/v1/user/orgs" \
  "/api/v1/user/repos" \
  "/api/v1/user/emails" \
  "/api/v1/orgs/org_beta" \
  "/api/v1/orgs/org_beta/repos" \
  "/api/v1/orgs/org_beta/hooks" \
  "/api/v1/repos/org_beta/vault-b" \
  "/api/v1/repos/org_beta/vault-b/branches" \
  "/api/v1/repos/org_beta/vault-b/labels" \
  "/api/v1/repos/org_beta/vault-b/labels/${LABEL_B_ID}" \
  "/api/v1/repos/org_beta/vault-b/issues" \
  "/api/v1/repos/org_beta/vault-b/milestones"
do
  curl -fsS -H "Authorization: ${GITEA_B_AUTH}" "${PROXY_URL}${ep}" >/dev/null
done
curl -fsS -H "Authorization: ${GITEA_B_AUTH}" -X PATCH -H "Content-Type: application/json" \
  -d '{"description":"beta-label-note"}' \
  "${PROXY_URL}/api/v1/repos/org_beta/vault-b/labels/${LABEL_B_ID}" >/dev/null
kill -INT "${PID_B}" && wait "${PID_B}" || true

# Phase 1: Clean Negative check on unmodified Gitea 1.25.4 (expected exit 0, 0% FPR, >=3 SKIPPED_EMPTY).
"${TENANTDIFF_BIN}" check \
  --config holdout-gitea/tenantdiff.yaml \
  --trace-a "${TRACE_A}" \
  --trace-b "${TRACE_B}" \
  --profile pr-gate \
  --format json \
  --out "${OUT_DIR}/clean_negative.json" 2>"${OUT_DIR}/clean_negative.stderr.log" || true

# Phase 2 (P1 Read IDOR): Controlled collaborator read grant on private repo org_alpha/vault-a -> expected exit 1 TD001.
bash scripts/sqlite_reset.sh restore "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/api/v1/version"
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -X PUT -H "Content-Type: application/json" \
  -d '{"permission":"read"}' "${BASE_URL}/api/v1/repos/org_alpha/vault-a/collaborators/tenant_b" >/dev/null
"${TENANTDIFF_BIN}" check \
  --config holdout-gitea/tenantdiff.yaml \
  --trace-a "${TRACE_A}" \
  --trace-b "${TRACE_B}" \
  --profile pr-gate \
  --format json \
  --out "${OUT_DIR}/controlled_p1_read.json" 2>"${OUT_DIR}/controlled_p1_read.stderr.log" || true

# Phase 3 (P2 Causal Write): Controlled collaborator write grant + --allow-mutations PATCH label -> expected exit 1 TD005 (C4).
bash scripts/sqlite_reset.sh restore "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/api/v1/version"
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -X PUT -H "Content-Type: application/json" \
  -d '{"permission":"write"}' "${BASE_URL}/api/v1/repos/org_alpha/vault-a/collaborators/tenant_b" >/dev/null
"${TENANTDIFF_BIN}" check \
  --config holdout-gitea/tenantdiff.yaml \
  --trace-a "${TRACE_A}" \
  --trace-b "${TRACE_B}" \
  --profile nightly-deep \
  --allow-mutations \
  --format json \
  --out "${OUT_DIR}/controlled_p2_write.json" 2>"${OUT_DIR}/controlled_p2_write.stderr.log" || true

# Phase 4 (P3 BFLA): Controlled org Owners team exposure to tenant_b -> expected exit 1 TD004 (C3_ADMIN_ONLY).
bash scripts/sqlite_reset.sh restore "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/api/v1/version"
curl -fsS -H "Authorization: ${GITEA_A_AUTH}" -X PUT \
  "${BASE_URL}/api/v1/teams/${OWNERS_TEAM_A_ID}/members/tenant_b" >/dev/null
"${TENANTDIFF_BIN}" check \
  --config holdout-gitea/tenantdiff.yaml \
  --trace-a "${TRACE_A}" \
  --trace-b "${TRACE_B}" \
  --profile pr-gate \
  --format json \
  --out "${OUT_DIR}/controlled_p3_bfla.json" 2>"${OUT_DIR}/controlled_p3_bfla.stderr.log" || true

# Restore clean state after testing.
bash scripts/sqlite_reset.sh restore "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/api/v1/version"

for f in "${OUT_DIR}"/*.stderr.log; do
  if [ -s "$f" ]; then
    echo "=== $f ==="
    cat "$f"
  fi
done

python3 - "${OUT_DIR}/clean_negative.json" "${OUT_DIR}/controlled_p1_read.json" "${OUT_DIR}/controlled_p2_write.json" "${OUT_DIR}/controlled_p3_bfla.json" <<'PY'
import json, sys

clean = json.load(open(sys.argv[1], encoding="utf-8"))["result"]
cb = clean["balance"]
assert clean["exit_code"] == 0, f"expected clean exit=0, got {clean['exit_code']}: {clean.get('integrity_errors')}"
assert cb["confirmed"] == 0, f"expected 0% FPR on clean Gitea, got {cb}"
assert cb["inconclusive"] == 0, f"expected 0 inconclusive on clean Gitea, got {cb}"
assert cb["skipped_empty"] >= 3, f"expected >=3 skipped_empty on clean Gitea, got {cb}"
assert cb["total_unique_routes"] >= 15, f"expected >=15 routes on clean Gitea, got {cb}"

p1 = json.load(open(sys.argv[2], encoding="utf-8"))["result"]
assert p1["exit_code"] == 1 and any(f["status"] == "CONFIRMED" and f.get("rule_id") == "TD001" for f in p1["findings"]), p1["findings"]

p2 = json.load(open(sys.argv[3], encoding="utf-8"))["result"]
assert p2["exit_code"] == 1 and any(
    f["method"] == "PATCH" and f["status"] == "CONFIRMED" and f.get("rule_id") == "TD005" and f.get("evidence", {}).get("confirm_basis") == "C4_CAUSAL_WRITE"
    for f in p2["findings"]
), p2["findings"]

p3 = json.load(open(sys.argv[4], encoding="utf-8"))["result"]
assert p3["exit_code"] == 1 and any(
    f["status"] == "CONFIRMED" and f.get("rule_id") == "TD004" and f.get("evidence", {}).get("confirm_basis") == "C3_ADMIN_ONLY"
    for f in p3["findings"]
), p3["findings"]
PY

python3 scripts/summarize_result.py "${OUT_DIR}" \
  "gitea_1.25.4_clean_negative=${OUT_DIR}/clean_negative.json:0" \
  "gitea_1.25.4_controlled_p1_read=${OUT_DIR}/controlled_p1_read.json:1" \
  "gitea_1.25.4_controlled_p2_write=${OUT_DIR}/controlled_p2_write.json:1" \
  "gitea_1.25.4_controlled_p3_bfla=${OUT_DIR}/controlled_p3_bfla.json:1"
