#!/usr/bin/env bash
set -euo pipefail

TENANTDIFF_BIN="${TENANTDIFF_BIN:-tenantdiff}"
OUT_DIR="results/directus"
WORK_DIR="$(mktemp -d)"
CONTAINER="td-directus-tier1"
APP_PORT=18055
PROXY_PORT=18083
BASE_URL="http://127.0.0.1:${APP_PORT}"
PROXY_URL="http://127.0.0.1:${PROXY_PORT}"
DB_HOST_PATH="${WORK_DIR}/db/data.db"
SNAP_PATH="${WORK_DIR}/data.clean.db"

mkdir -p "${OUT_DIR}" "${WORK_DIR}/db"
chmod 755 "${WORK_DIR}"
chmod 777 "${WORK_DIR}/db"
sudo chown -R 1000:1000 "${WORK_DIR}/db" 2>/dev/null || true

cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "=== Directus failure diagnostics (exit=$rc) ===" >&2
    docker ps -a --filter "name=${CONTAINER}" >&2 || true
    docker logs --tail 80 "${CONTAINER}" >&2 || true
  fi
  docker rm -f "${CONTAINER}" >/dev/null 2>&1 || true
  rm -rf "${WORK_DIR}" 2>/dev/null || sudo rm -rf "${WORK_DIR}" || true
  rm -f "${OUT_DIR}"/trace_*.jsonl
}
trap cleanup EXIT

docker run -d --name "${CONTAINER}" -p "127.0.0.1:${APP_PORT}:8055" \
  -v "${WORK_DIR}/db:/directus/database" \
  -e KEY="td-bench-directus-key-01" \
  -e SECRET="td-bench-directus-secret-01" \
  -e ADMIN_EMAIL="admin@example.com" \
  -e ADMIN_PASSWORD="admin-pass-directus" \
  -e DB_CLIENT="sqlite3" \
  -e DB_FILENAME="/directus/database/data.db" \
  -e HOST="0.0.0.0" \
  -e PORT="8055" \
  -e WEBSOCKETS_ENABLED="false" \
  directus/directus:10.13.1 >/dev/null

for _ in $(seq 1 90); do
  if curl -fsS "${BASE_URL}/server/ping" >/dev/null 2>&1; then
    break
  fi
  if [ "$(docker inspect -f '{{.State.Running}}' "${CONTAINER}" 2>/dev/null || echo false)" != "true" ]; then
    echo "ERROR: ${CONTAINER} stopped during startup" >&2
    exit 1
  fi
  sleep 2
done
curl -fsS "${BASE_URL}/server/ping" >/dev/null

admin_login() {
  curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"admin@example.com","password":"admin-pass-directus"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])'
}

ADMIN_TOK=$(admin_login)

# Bootstrap collections:
# - invoices (private per tenant_label, read+update)
# - projects (private per tenant_label, read-only)
# - announcements (shared authenticated collection NOT in shared_endpoints, exercises V_shared_item)
# - archived_notes (private per tenant_label, unseeded empty -> SKIPPED_EMPTY on wrapped {"data":[]})
# - public_catalog (shared in policy.shared_endpoints -> SKIPPED_POLICY)
curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"collection":"invoices","schema":{},"meta":{"singleton":false},"fields":[{"field":"id","type":"integer","schema":{"is_primary_key":true,"has_auto_increment":true}},{"field":"tenant_label","type":"string","schema":{}},{"field":"secret_note","type":"string","schema":{}},{"field":"status","type":"string","schema":{}}]}' \
  "${BASE_URL}/collections" >/dev/null

curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"collection":"projects","schema":{},"meta":{"singleton":false},"fields":[{"field":"id","type":"integer","schema":{"is_primary_key":true,"has_auto_increment":true}},{"field":"tenant_label","type":"string","schema":{}},{"field":"code_name","type":"string","schema":{}},{"field":"tier","type":"string","schema":{}}]}' \
  "${BASE_URL}/collections" >/dev/null

curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"collection":"announcements","schema":{},"meta":{"singleton":false},"fields":[{"field":"id","type":"integer","schema":{"is_primary_key":true,"has_auto_increment":true}},{"field":"title","type":"string","schema":{}},{"field":"category","type":"string","schema":{}}]}' \
  "${BASE_URL}/collections" >/dev/null

curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"collection":"archived_notes","schema":{},"meta":{"singleton":false},"fields":[{"field":"id","type":"integer","schema":{"is_primary_key":true,"has_auto_increment":true}},{"field":"tenant_label","type":"string","schema":{}},{"field":"body","type":"string","schema":{}}]}' \
  "${BASE_URL}/collections" >/dev/null

curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"collection":"public_catalog","schema":{},"meta":{"singleton":false},"fields":[{"field":"id","type":"integer","schema":{"is_primary_key":true,"has_auto_increment":true}},{"field":"title","type":"string","schema":{}}]}' \
  "${BASE_URL}/collections" >/dev/null

ROLE_A=$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"name":"tenant_a_role","app_access":false,"admin_access":false}' \
  "${BASE_URL}/roles" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
ROLE_B=$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"name":"tenant_b_role","app_access":false,"admin_access":false}' \
  "${BASE_URL}/roles" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')

# Self-scoped user/role/preset permissions + clean tenant-scoped RBAC on custom collections.
for ROLE_AND_TENANT in "${ROLE_A}:org_a" "${ROLE_B}:org_b"; do
  RID="${ROLE_AND_TENANT%%:*}"
  TEN="${ROLE_AND_TENANT##*:}"
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"directus_users\",\"action\":\"read\",\"fields\":[\"id\",\"email\",\"status\"],\"permissions\":{\"id\":{\"_eq\":\"\$CURRENT_USER\"}}}" \
    "${BASE_URL}/permissions" >/dev/null
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"directus_roles\",\"action\":\"read\",\"fields\":[\"id\",\"name\"],\"permissions\":{\"id\":{\"_eq\":\"\$CURRENT_ROLE\"}}}" \
    "${BASE_URL}/permissions" >/dev/null
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"directus_presets\",\"action\":\"read\",\"fields\":[\"id\",\"bookmark\",\"collection\"],\"permissions\":{\"user\":{\"_eq\":\"\$CURRENT_USER\"}}}" \
    "${BASE_URL}/permissions" >/dev/null
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"public_catalog\",\"action\":\"read\",\"fields\":[\"*\"]}" \
    "${BASE_URL}/permissions" >/dev/null
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"announcements\",\"action\":\"read\",\"fields\":[\"*\"]}" \
    "${BASE_URL}/permissions" >/dev/null
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"invoices\",\"action\":\"read\",\"fields\":[\"*\"],\"permissions\":{\"tenant_label\":{\"_eq\":\"${TEN}\"}}}" \
    "${BASE_URL}/permissions" >/dev/null
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"invoices\",\"action\":\"update\",\"fields\":[\"secret_note\"],\"permissions\":{\"tenant_label\":{\"_eq\":\"${TEN}\"}}}" \
    "${BASE_URL}/permissions" >/dev/null
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"projects\",\"action\":\"read\",\"fields\":[\"*\"],\"permissions\":{\"tenant_label\":{\"_eq\":\"${TEN}\"}}}" \
    "${BASE_URL}/permissions" >/dev/null
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
    -d "{\"role\":\"${RID}\",\"collection\":\"archived_notes\",\"action\":\"read\",\"fields\":[\"*\"],\"permissions\":{\"tenant_label\":{\"_eq\":\"${TEN}\"}}}" \
    "${BASE_URL}/permissions" >/dev/null
done

curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d "{\"email\":\"a@example.com\",\"password\":\"pass-a-local\",\"role\":\"${ROLE_A}\",\"status\":\"active\"}" \
  "${BASE_URL}/users" >/dev/null
curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d "{\"email\":\"b@example.com\",\"password\":\"pass-b-local\",\"role\":\"${ROLE_B}\",\"status\":\"active\"}" \
  "${BASE_URL}/users" >/dev/null

INV_A=$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"tenant_label":"org_a","secret_note":"canary-directus-acme-4422","status":"open"}' \
  "${BASE_URL}/items/invoices" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"tenant_label":"org_a","secret_note":"acme-secondary-note","status":"open"}' \
  "${BASE_URL}/items/invoices" >/dev/null

INV_B=$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"tenant_label":"org_b","secret_note":"globex-invoice-safe","status":"open"}' \
  "${BASE_URL}/items/invoices" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"tenant_label":"org_b","secret_note":"globex-secondary-note","status":"open"}' \
  "${BASE_URL}/items/invoices" >/dev/null

PROJ_A=$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"tenant_label":"org_a","code_name":"acme-apollo-project","tier":"enterprise"}' \
  "${BASE_URL}/items/projects" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
PROJ_B=$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"tenant_label":"org_b","code_name":"globex-hermes-project","tier":"enterprise"}' \
  "${BASE_URL}/items/projects" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')

ANN_1=$(curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"title":"maintenance-window-notice","category":"platform"}' \
  "${BASE_URL}/items/announcements" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"title":"release-notes-v10","category":"platform"}' \
  "${BASE_URL}/items/announcements" >/dev/null

curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -H "Content-Type: application/json" \
  -d '{"title":"public-doc"}' "${BASE_URL}/items/public_catalog" >/dev/null

export DIRECTUS_A_TOKEN
export DIRECTUS_B_TOKEN
DIRECTUS_A_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
  -d '{"email":"a@example.com","password":"pass-a-local"}' \
  "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')
DIRECTUS_B_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
  -d '{"email":"b@example.com","password":"pass-b-local"}' \
  "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')

# Deterministic SQLite snapshot via docker stop -> clean copy -> docker start.
bash scripts/sqlite_reset.sh snapshot "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/server/ping"

record_traces() {
  local prefix="$1"
  local ta="${OUT_DIR}/trace_${prefix}_a.jsonl"
  local tb="${OUT_DIR}/trace_${prefix}_b.jsonl"

  # Trace A (21 unique endpoints across custom collections, queries, empty wrappers, and system schema).
  "${TENANTDIFF_BIN}" record --upstream "${BASE_URL}" --listen "127.0.0.1:${PROXY_PORT}" --out "${ta}" --actor tenant_a >/dev/null 2>&1 &
  local pid_a=$!
  sleep 1
  curl -fsS -H "Authorization: Bearer ${DIRECTUS_A_TOKEN}" "${PROXY_URL}/items/invoices/${INV_A}?fields=*" >/dev/null
  curl -fsS -H "Authorization: Bearer ${DIRECTUS_A_TOKEN}" -X PATCH -H "Content-Type: application/json" \
    -d '{"secret_note":"canary-directus-acme-4422"}' "${PROXY_URL}/items/invoices/${INV_A}" >/dev/null
  for ep in \
    "/server/info" \
    "/items/public_catalog" \
    "/items/invoices?limit=10&page=1" \
    "/items/invoices?fields=id,status&limit=5" \
    "/items/projects/${PROJ_A}" \
    "/items/projects?limit=10&page=1" \
    "/items/projects?fields=id,tier" \
    "/items/announcements" \
    "/items/announcements/${ANN_1}" \
    "/items/announcements?fields=id,category" \
    "/items/archived_notes" \
    "/users/me" \
    "/users/me?fields=id,email,status" \
    "/users" \
    "/roles" \
    "/roles/${ROLE_A}" \
    "/presets" \
    "/items/invoices?meta=total_count&limit=5" \
    "/items/invoices?filter[status][_eq]=open" \
    "/items/projects?meta=total_count&limit=5"
  do
    curl -g -fsS -H "Authorization: Bearer ${DIRECTUS_A_TOKEN}" "${PROXY_URL}${ep}" >/dev/null
  done
  kill -INT "${pid_a}" && wait "${pid_a}" || true

  # Trace B on peer tenant resources & shared routes.
  "${TENANTDIFF_BIN}" record --upstream "${BASE_URL}" --listen "127.0.0.1:${PROXY_PORT}" --out "${tb}" --actor tenant_b >/dev/null 2>&1 &
  local pid_b=$!
  sleep 1
  curl -fsS -H "Authorization: Bearer ${DIRECTUS_B_TOKEN}" "${PROXY_URL}/items/invoices/${INV_B}?fields=*" >/dev/null
  curl -fsS -H "Authorization: Bearer ${DIRECTUS_B_TOKEN}" -X PATCH -H "Content-Type: application/json" \
    -d '{"secret_note":"globex-invoice-safe"}' "${PROXY_URL}/items/invoices/${INV_B}" >/dev/null
  for ep in \
    "/server/info" \
    "/items/public_catalog" \
    "/items/invoices?limit=10&page=1" \
    "/items/invoices?fields=id,status&limit=5" \
    "/items/projects/${PROJ_B}" \
    "/items/projects?limit=10&page=1" \
    "/items/projects?fields=id,tier" \
    "/items/announcements" \
    "/items/announcements/${ANN_1}" \
    "/items/announcements?fields=id,category" \
    "/items/archived_notes" \
    "/users/me" \
    "/users/me?fields=id,email,status" \
    "/users" \
    "/roles" \
    "/roles/${ROLE_B}" \
    "/presets" \
    "/items/invoices?meta=total_count&limit=5" \
    "/items/invoices?filter[status][_eq]=open" \
    "/items/projects?meta=total_count&limit=5"
  do
    curl -g -fsS -H "Authorization: Bearer ${DIRECTUS_B_TOKEN}" "${PROXY_URL}${ep}" >/dev/null
  done
  kill -INT "${pid_b}" && wait "${pid_b}" || true
}

# Phase 1: Clean Negative FPR check (expected exit 0).
record_traces "clean"
"${TENANTDIFF_BIN}" check \
  --config targets/directus/tenantdiff.yaml \
  --trace-a "${OUT_DIR}/trace_clean_a.jsonl" \
  --trace-b "${OUT_DIR}/trace_clean_b.jsonl" \
  --profile pr-gate \
  --format json \
  --out "${OUT_DIR}/clean_negative.json" 2>"${OUT_DIR}/clean_negative.stderr.log" || true

# Deterministic SQLite restore before introducing controlled RBAC regression.
bash scripts/sqlite_reset.sh restore "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/server/ping"

# Refresh tokens post-restart and grant unscoped read+update on invoices to tenant_b_role (controlled RBAC bug).
ADMIN_TOK=$(admin_login)
DIRECTUS_A_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
  -d '{"email":"a@example.com","password":"pass-a-local"}' \
  "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')
DIRECTUS_B_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
  -d '{"email":"b@example.com","password":"pass-b-local"}' \
  "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')

for PERM_ID in $(curl -g -fsS -H "Authorization: Bearer ${ADMIN_TOK}" \
  "${BASE_URL}/permissions?filter[role][_eq]=${ROLE_B}&filter[collection][_eq]=invoices" | \
  python3 -c 'import json,sys; print("\n".join(str(x["id"]) for x in json.load(sys.stdin)["data"]))'); do
  curl -fsS -H "Authorization: Bearer ${ADMIN_TOK}" -X PATCH -H "Content-Type: application/json" \
    -d '{"permissions":{}}' "${BASE_URL}/permissions/${PERM_ID}" >/dev/null
done

# Phase 2: Controlled ?fields=* partial leak (Read-Only -> exit 1) & GET-paired PATCH (--allow-mutations -> exit 1).
record_traces "vuln"
"${TENANTDIFF_BIN}" check \
  --config targets/directus/tenantdiff.yaml \
  --trace-a "${OUT_DIR}/trace_vuln_a.jsonl" \
  --trace-b "${OUT_DIR}/trace_vuln_b.jsonl" \
  --profile pr-gate \
  --format json \
  --out "${OUT_DIR}/controlled_readonly.json" 2>"${OUT_DIR}/controlled_readonly.stderr.log" || true

"${TENANTDIFF_BIN}" check \
  --config targets/directus/tenantdiff.yaml \
  --trace-a "${OUT_DIR}/trace_vuln_a.jsonl" \
  --trace-b "${OUT_DIR}/trace_vuln_b.jsonl" \
  --profile nightly-deep \
  --allow-mutations \
  --format json \
  --out "${OUT_DIR}/controlled_mutations.json" 2>"${OUT_DIR}/controlled_mutations.stderr.log" || true

# Deterministic SQLite restore after mutation testing.
bash scripts/sqlite_reset.sh restore "${CONTAINER}" "${DB_HOST_PATH}" "${SNAP_PATH}" "${BASE_URL}/server/ping"

for f in "${OUT_DIR}"/*.stderr.log; do
  if [ -s "$f" ]; then
    echo "=== $f ==="
    cat "$f"
  fi
done

python3 - "${OUT_DIR}/clean_negative.json" "${OUT_DIR}/controlled_readonly.json" "${OUT_DIR}/controlled_mutations.json" <<'PY'
import json, sys

clean = json.load(open(sys.argv[1], encoding="utf-8"))["result"]
cb = clean["balance"]
assert clean["exit_code"] == 0, f"expected clean exit=0, got {clean['exit_code']}: {clean.get('integrity_errors')}"
assert cb["confirmed"] == 0, f"expected 0% FPR on clean Directus, got {cb}"
assert cb["inconclusive"] == 0, f"expected 0 inconclusive on clean Directus, got {cb}"
assert cb["skipped_empty"] >= 1, f"expected >=1 skipped_empty on clean Directus, got {cb}"
assert cb["total_unique_routes"] >= 18, f"expected >=18 routes on clean Directus, got {cb}"

ro = json.load(open(sys.argv[2], encoding="utf-8"))["result"]
assert ro["exit_code"] == 1 and ro["balance"]["confirmed"] >= 1, f"expected readonly exit=1 CONFIRMED>=1, got {ro['balance']}"

mut = json.load(open(sys.argv[3], encoding="utf-8"))["result"]
assert mut["exit_code"] == 1, f"expected mutations exit=1, got {mut['exit_code']}"
patch_confirmed = False
for f in mut["findings"]:
    ev = f.get("evidence", {})
    print(f"Finding: {f['method']} {f['route_template']} -> {f['status']} rule={f.get('rule_id','')} basis={ev.get('confirm_basis','')} reason={ev.get('reason','')}")
    if f["method"] == "PATCH" and f["status"] == "CONFIRMED" and f.get("rule_id") == "TD005":
        patch_confirmed = True
if not patch_confirmed:
    raise SystemExit("ERROR: Expected Directus GET-paired PATCH to produce CONFIRMED TD005")
PY

python3 scripts/summarize_result.py "${OUT_DIR}" \
  "directus_clean_negative=${OUT_DIR}/clean_negative.json:0" \
  "directus_controlled_readonly=${OUT_DIR}/controlled_readonly.json:1" \
  "directus_controlled_mutations=${OUT_DIR}/controlled_mutations.json:1"
