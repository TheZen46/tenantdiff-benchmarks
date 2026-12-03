#!/usr/bin/env bash
set -euo pipefail

# Validates real Directus CVE-2024-6534 (GHSA-3fff-gqw3-vj86):
# Affected versions: Directus <= 10.13.1 (tested with directus/directus:10.13.0)
# Patched version:   Directus 10.13.2 (tested with directus/directus:10.13.2)

TENANTDIFF_BIN="${TENANTDIFF_BIN:-tenantdiff}"
OUT_DIR="results/directus-cve"
APP_PORT=18056
PROXY_PORT=18086
BASE_URL="http://127.0.0.1:${APP_PORT}"
PROXY_URL="http://127.0.0.1:${PROXY_PORT}"

mkdir -p "${OUT_DIR}"

run_directus_phase() {
  local image_tag="$1"
  local phase="$2"
  local container="td-directus-cve-${phase}"
  local work_dir
  work_dir="$(mktemp -d)"
  local db_host_path="${work_dir}/db/data.db"
  local snap_path="${work_dir}/data.clean.db"

  mkdir -p "${work_dir}/db"
  chmod 755 "${work_dir}"
  chmod 777 "${work_dir}/db"
  sudo chown -R 1000:1000 "${work_dir}/db" 2>/dev/null || true

  cleanup_phase() {
    local rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "=== Directus ${phase} (${image_tag}) failure diagnostics (exit=$rc) ===" >&2
      docker ps -a --filter "name=${container}" >&2 || true
      docker logs --tail 80 "${container}" >&2 || true
    fi
    docker rm -f "${container}" >/dev/null 2>&1 || true
    rm -rf "${work_dir}" 2>/dev/null || sudo rm -rf "${work_dir}" || true
    rm -f "${OUT_DIR}/trace_${phase}_"*.jsonl
  }
  trap cleanup_phase RETURN

  echo "=== Phase ${phase}: booting ${image_tag} ==="
  docker run -d --name "${container}" -p "127.0.0.1:${APP_PORT}:8055" \
    -v "${work_dir}/db:/directus/database" \
    -e KEY="td-bench-directus-cve-key" \
    -e SECRET="td-bench-directus-cve-secret" \
    -e ADMIN_EMAIL="admin@example.com" \
    -e ADMIN_PASSWORD="admin-pass-directus" \
    -e DB_CLIENT="sqlite3" \
    -e DB_FILENAME="/directus/database/data.db" \
    -e HOST="0.0.0.0" \
    -e PORT="8055" \
    -e WEBSOCKETS_ENABLED="false" \
    "${image_tag}" >/dev/null

  for _ in $(seq 1 90); do
    if curl -fsS "${BASE_URL}/server/ping" >/dev/null 2>&1; then
      break
    fi
    if [ "$(docker inspect -f '{{.State.Running}}' "${container}" 2>/dev/null || echo false)" != "true" ]; then
      echo "ERROR: ${container} stopped during startup" >&2
      return 1
    fi
    sleep 2
  done
  curl -fsS "${BASE_URL}/server/ping" >/dev/null

  local admin_tok
  admin_tok=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"admin@example.com","password":"admin-pass-directus"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')

  local role_a role_b
  role_a=$(curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
    -d '{"name":"cve_tenant_a","app_access":false,"admin_access":false}' \
    "${BASE_URL}/roles" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
  role_b=$(curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
    -d '{"name":"cve_tenant_b","app_access":false,"admin_access":false}' \
    "${BASE_URL}/roles" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')

  for rid in "${role_a}" "${role_b}"; do
    curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
      -d "{\"role\":\"${rid}\",\"collection\":\"directus_users\",\"action\":\"read\",\"fields\":[\"id\",\"email\",\"status\"],\"permissions\":{\"id\":{\"_eq\":\"\$CURRENT_USER\"}}}" \
      "${BASE_URL}/permissions" >/dev/null
    curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
      -d "{\"role\":\"${rid}\",\"collection\":\"directus_roles\",\"action\":\"read\",\"fields\":[\"id\",\"name\"],\"permissions\":{\"id\":{\"_eq\":\"\$CURRENT_ROLE\"}}}" \
      "${BASE_URL}/permissions" >/dev/null
    for act in read create update delete; do
      curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
        -d "{\"role\":\"${rid}\",\"collection\":\"directus_presets\",\"action\":\"${act}\",\"fields\":[\"*\"],\"permissions\":{\"user\":{\"_eq\":\"\$CURRENT_USER\"}}}" \
        "${BASE_URL}/permissions" >/dev/null
    done
  done

  local user_a user_b
  user_a=$(curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
    -d "{\"email\":\"a@example.com\",\"password\":\"pass-a-local\",\"role\":\"${role_a}\",\"status\":\"active\"}" \
    "${BASE_URL}/users" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
  user_b=$(curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
    -d "{\"email\":\"b@example.com\",\"password\":\"pass-b-local\",\"role\":\"${role_b}\",\"status\":\"active\"}" \
    "${BASE_URL}/users" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')

  export DIRECTUS_A_TOKEN DIRECTUS_B_TOKEN
  DIRECTUS_A_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"a@example.com","password":"pass-a-local"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')
  DIRECTUS_B_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"b@example.com","password":"pass-b-local"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')

  local preset_a preset_b
  preset_a=$(curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
    -d "{\"user\":\"${user_a}\",\"bookmark\":\"canary-directus-preset-alpha\",\"collection\":\"directus_users\"}" \
    "${BASE_URL}/presets" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')
  preset_b=$(curl -fsS -H "Authorization: Bearer ${admin_tok}" -H "Content-Type: application/json" \
    -d "{\"user\":\"${user_b}\",\"bookmark\":\"globex-preset-beta\",\"collection\":\"directus_users\"}" \
    "${BASE_URL}/presets" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["id"])')

  bash scripts/sqlite_reset.sh snapshot "${container}" "${db_host_path}" "${snap_path}" "${BASE_URL}/server/ping"

  # Refresh tokens after container restart.
  DIRECTUS_A_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"a@example.com","password":"pass-a-local"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')
  DIRECTUS_B_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"b@example.com","password":"pass-b-local"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')

  local ta="${OUT_DIR}/trace_${phase}_a.jsonl"
  local tb="${OUT_DIR}/trace_${phase}_b.jsonl"

  "${TENANTDIFF_BIN}" record --upstream "${BASE_URL}" --listen "127.0.0.1:${PROXY_PORT}" --out "${ta}" --actor tenant_a >/dev/null 2>&1 &
  local pid_a=$!
  sleep 1
  for ep in "/server/info" "/users/me" "/roles" "/presets" "/presets/${preset_a}"; do
    curl -g -fsS -H "Authorization: Bearer ${DIRECTUS_A_TOKEN}" "${PROXY_URL}${ep}" >/dev/null
  done
  curl -fsS -H "Authorization: Bearer ${DIRECTUS_A_TOKEN}" -X PATCH -H "Content-Type: application/json" \
    -d '{"bookmark":"canary-directus-preset-alpha"}' "${PROXY_URL}/presets/${preset_a}" >/dev/null
  kill -INT "${pid_a}" && wait "${pid_a}" || true

  "${TENANTDIFF_BIN}" record --upstream "${BASE_URL}" --listen "127.0.0.1:${PROXY_PORT}" --out "${tb}" --actor tenant_b >/dev/null 2>&1 &
  local pid_b=$!
  sleep 1
  for ep in "/server/info" "/users/me" "/roles" "/presets" "/presets/${preset_b}"; do
    curl -g -fsS -H "Authorization: Bearer ${DIRECTUS_B_TOKEN}" "${PROXY_URL}${ep}" >/dev/null
  done
  curl -fsS -H "Authorization: Bearer ${DIRECTUS_B_TOKEN}" -X PATCH -H "Content-Type: application/json" \
    -d '{"bookmark":"globex-preset-beta"}' "${PROXY_URL}/presets/${preset_b}" >/dev/null
  kill -INT "${pid_b}" && wait "${pid_b}" || true

  # Restore clean DB before JSON run, then restore again before SARIF run.
  bash scripts/sqlite_reset.sh restore "${container}" "${db_host_path}" "${snap_path}" "${BASE_URL}/server/ping"
  DIRECTUS_A_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"a@example.com","password":"pass-a-local"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')
  DIRECTUS_B_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"b@example.com","password":"pass-b-local"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')

  "${TENANTDIFF_BIN}" check \
    --config targets/directus-cve/tenantdiff.yaml \
    --trace-a "${ta}" \
    --trace-b "${tb}" \
    --profile nightly-deep \
    --allow-mutations \
    --format json \
    --out "${OUT_DIR}/${phase}.json" 2>"${OUT_DIR}/${phase}.stderr.log" || true

  bash scripts/sqlite_reset.sh restore "${container}" "${db_host_path}" "${snap_path}" "${BASE_URL}/server/ping"
  DIRECTUS_A_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"a@example.com","password":"pass-a-local"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')
  DIRECTUS_B_TOKEN=$(curl -fsS -H "Content-Type: application/json" \
    -d '{"email":"b@example.com","password":"pass-b-local"}' \
    "${BASE_URL}/auth/login" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["access_token"])')

  "${TENANTDIFF_BIN}" check \
    --config targets/directus-cve/tenantdiff.yaml \
    --trace-a "${ta}" \
    --trace-b "${tb}" \
    --profile nightly-deep \
    --allow-mutations \
    --format sarif \
    --sarif-min-severity confirmed \
    --out "${OUT_DIR}/${phase}.sarif" 2>>"${OUT_DIR}/${phase}.stderr.log" || true
}

run_directus_phase "directus/directus:10.13.0" "vuln_10_13_0"
run_directus_phase "directus/directus:10.13.2" "patched_10_13_2"

for f in "${OUT_DIR}"/*.stderr.log; do
  if [ -s "$f" ]; then
    echo "=== $f ==="
    cat "$f"
  fi
done

python3 - "${OUT_DIR}/vuln_10_13_0.json" "${OUT_DIR}/vuln_10_13_0.sarif" "${OUT_DIR}/patched_10_13_2.json" <<'PY'
import json, sys

vuln = json.load(open(sys.argv[1], encoding="utf-8"))["result"]
assert vuln["exit_code"] == 1, f"expected 10.13.0 exit_code=1, got {vuln['exit_code']} balance={vuln['balance']} errs={vuln.get('integrity_errors')}"

td006 = [
    f for f in vuln["findings"]
    if f["method"] == "PATCH" and f["status"] == "CONFIRMED"
    and f.get("rule_id") == "TD006"
    and f.get("evidence", {}).get("confirm_basis") == "C4_CAUSAL_FK_INJECTION"
]
for f in vuln["findings"]:
    ev = f.get("evidence", {})
    print(f"[10.13.0] {f['method']} {f['route_template']} -> {f['status']} rule={f.get('rule_id','')} basis={ev.get('confirm_basis','')} reason={ev.get('reason','')}")
assert len(td006) >= 1, f"expected CONFIRMED TD006 (C4_CAUSAL_FK_INJECTION) on Directus 10.13.0, findings={vuln['findings']}"

sarif = json.load(open(sys.argv[2], encoding="utf-8"))
results = sarif["runs"][0]["results"]
sarif_td006 = [r for r in results if r["ruleId"] == "TD006" and r["level"] == "error"]
assert len(sarif_td006) >= 1, f"expected SARIF TD006 error alert on 10.13.0, results={results}"

patched = json.load(open(sys.argv[3], encoding="utf-8"))["result"]
for f in patched["findings"]:
    ev = f.get("evidence", {})
    print(f"[10.13.2] {f['method']} {f['route_template']} -> {f['status']} rule={f.get('rule_id','')} basis={ev.get('confirm_basis','')} reason={ev.get('reason','')}")
pb = patched["balance"]
assert patched["exit_code"] == 0, f"expected 10.13.2 patched exit_code=0, got {patched['exit_code']} balance={pb} errs={patched.get('integrity_errors')}"
assert pb["confirmed"] == 0 and pb["inconclusive"] == 0, f"expected 0 confirmed and 0 inconclusive on patched 10.13.2, got {pb}"
PY

python3 scripts/summarize_result.py "${OUT_DIR}" \
  "directus_10_13_0_vuln=${OUT_DIR}/vuln_10_13_0.json:1" \
  "directus_10_13_2_patched=${OUT_DIR}/patched_10_13_2.json:0"
