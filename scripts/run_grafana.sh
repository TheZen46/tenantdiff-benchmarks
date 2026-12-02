#!/usr/bin/env bash
set -euo pipefail

TENANTDIFF_BIN="${TENANTDIFF_BIN:-tenantdiff}"
OUT_DIR="results/grafana"
mkdir -p "${OUT_DIR}"

cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "=== Grafana failure diagnostics (exit=$rc) ===" >&2
    docker ps -a --filter "name=td-grafana-" >&2 || true
    docker logs td-grafana-vuln_8_3_4 >&2 || true
    docker logs td-grafana-fix_8_3_5 >&2 || true
  fi
  docker rm -f td-grafana-vuln_8_3_4 td-grafana-fix_8_3_5 >/dev/null 2>&1 || true
  rm -f "${OUT_DIR}"/trace_*.jsonl
}
trap cleanup EXIT

start_grafana() {
  local name="$1"
  local image="$2"
  local port="$3"
  docker rm -f "${name}" >/dev/null 2>&1 || true
  docker run -d --name "${name}" -p "127.0.0.1:${port}:3000" \
    -e GF_SECURITY_ADMIN_USER=admin \
    -e GF_SECURITY_ADMIN_PASSWORD=admin-pass-local \
    -e GF_USERS_EDITORS_CAN_ADMIN=false \
    -e GF_LOG_LEVEL=warn \
    "${image}" >/dev/null

  for _ in $(seq 1 90); do
    if curl -fsS "http://127.0.0.1:${port}/api/health" >/dev/null 2>&1; then
      return 0
    fi
    if [ "$(docker inspect -f '{{.State.Running}}' "${name}" 2>/dev/null || echo false)" != "true" ]; then
      echo "ERROR: ${name} (${image}) stopped during startup" >&2
      return 1
    fi
    sleep 1
  done
  echo "ERROR: ${name} (${image}) failed healthcheck on port ${port}" >&2
  return 1
}

seed_grafana() {
  local base="$1"
  local admin_auth="admin:admin-pass-local"

  # Create user B as Viewer so CVE-2022-21713 team read IDOR applies on 8.3.4 and is blocked on 8.3.5.
  local b_id
  b_id=$(curl -fsS -u "${admin_auth}" -H "Content-Type: application/json" \
    -d '{"name":"Tenant B","email":"tenantb@example.com","login":"tenant_b","password":"tenantb-pass-local"}' \
    "${base}/api/admin/users" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
  curl -fsS -u "${admin_auth}" -X PATCH -H "Content-Type: application/json" \
    -d '{"role":"Viewer"}' "${base}/api/org/users/${b_id}" >/dev/null

  # Create Team A with admin (userId=1) as member so /api/teams/{id}/members returns non-empty JSON.
  # Create Team B with tenant_b as member for clean Twin-Trace pairing.
  local team_a_id team_b_id
  team_a_id=$(curl -fsS -u "${admin_auth}" -H "Content-Type: application/json" \
    -d '{"name":"canary-team-alpha-9911","email":"alpha@example.com"}' \
    "${base}/api/teams" | python3 -c 'import json,sys; print(json.load(sys.stdin)["teamId"])')
  curl -fsS -u "${admin_auth}" -H "Content-Type: application/json" \
    -d '{"userId":1}' "${base}/api/teams/${team_a_id}/members" >/dev/null

  team_b_id=$(curl -fsS -u "${admin_auth}" -H "Content-Type: application/json" \
    -d '{"name":"globex-team-beta-2026","email":"beta@example.com"}' \
    "${base}/api/teams" | python3 -c 'import json,sys; print(json.load(sys.stdin)["teamId"])')
  curl -fsS -u "${admin_auth}" -H "Content-Type: application/json" \
    -d "{\"userId\":${b_id}}" "${base}/api/teams/${team_b_id}/members" >/dev/null

  echo "${team_a_id}:${team_b_id}"
}

run_case() {
  local label="$1"
  local image="$2"
  local app_port="$3"
  local proxy_port="$4"
  local expected_exit="$5"

  local container="td-grafana-${label}"
  start_grafana "${container}" "${image}" "${app_port}"
  local ids
  ids=$(seed_grafana "http://127.0.0.1:${app_port}")
  local team_a_id="${ids%%:*}"
  local team_b_id="${ids##*:}"

  local base_url="http://127.0.0.1:${app_port}"
  local proxy_url="http://127.0.0.1:${proxy_port}"
  local trace_a="${OUT_DIR}/trace_${label}_a.jsonl"
  local trace_b="${OUT_DIR}/trace_${label}_b.jsonl"

  export GRAFANA_A_AUTH="Basic $(printf 'admin:admin-pass-local' | base64 -w0)"
  export GRAFANA_B_AUTH="Basic $(printf 'tenant_b:tenantb-pass-local' | base64 -w0)"

  "${TENANTDIFF_BIN}" record --upstream "${base_url}" --listen "127.0.0.1:${proxy_port}" --out "${trace_a}" --actor tenant_a >/dev/null 2>&1 &
  local pid_a=$!
  sleep 1
  curl -fsS -H "Authorization: ${GRAFANA_A_AUTH}" "${proxy_url}/api/health" >/dev/null
  curl -fsS -H "Authorization: ${GRAFANA_A_AUTH}" "${proxy_url}/api/teams/${team_a_id}" >/dev/null
  curl -fsS -H "Authorization: ${GRAFANA_A_AUTH}" "${proxy_url}/api/teams/${team_a_id}/members" >/dev/null || true
  curl -fsS -H "Authorization: ${GRAFANA_A_AUTH}" "${proxy_url}/api/user" >/dev/null
  kill -INT "${pid_a}" && wait "${pid_a}" || true

  "${TENANTDIFF_BIN}" record --upstream "${base_url}" --listen "127.0.0.1:${proxy_port}" --out "${trace_b}" --actor tenant_b >/dev/null 2>&1 &
  local pid_b=$!
  sleep 1
  curl -fsS -H "Authorization: ${GRAFANA_B_AUTH}" "${proxy_url}/api/teams/${team_b_id}" >/dev/null || true
  curl -fsS -H "Authorization: ${GRAFANA_B_AUTH}" "${proxy_url}/api/teams/${team_b_id}/members" >/dev/null || true
  curl -fsS -H "Authorization: ${GRAFANA_B_AUTH}" "${proxy_url}/api/user" >/dev/null
  kill -INT "${pid_b}" && wait "${pid_b}" || true

  local json_out="${OUT_DIR}/${label}.json"
  local term_out="${OUT_DIR}/${label}.terminal.txt"
  local sarif_out="${OUT_DIR}/${label}.sarif"
  set +e
  "${TENANTDIFF_BIN}" check \
    --config targets/grafana/tenantdiff.yaml \
    --base-url "${base_url}" \
    --trace-a "${trace_a}" \
    --trace-b "${trace_b}" \
    --profile pr-gate \
    --format json \
    --out "${json_out}" 2>"${OUT_DIR}/${label}.stderr.log"
  local actual_exit=$?
  "${TENANTDIFF_BIN}" check \
    --config targets/grafana/tenantdiff.yaml \
    --base-url "${base_url}" \
    --trace-a "${trace_a}" \
    --trace-b "${trace_b}" \
    --profile pr-gate \
    --format terminal \
    --out "${term_out}" >/dev/null 2>&1 || true
  "${TENANTDIFF_BIN}" check \
    --config targets/grafana/tenantdiff.yaml \
    --base-url "${base_url}" \
    --trace-a "${trace_a}" \
    --trace-b "${trace_b}" \
    --profile pr-gate \
    --format sarif \
    --out "${sarif_out}" >/dev/null 2>&1 || true
  set -e
  echo "Grafana ${label} (${image}): exit=${actual_exit} (expected=${expected_exit})"
  cat "${term_out}" 2>/dev/null || true
}

run_case "vuln_8_3_4" "grafana/grafana:8.3.4" 13001 18081 1
run_case "fix_8_3_5"  "grafana/grafana:8.3.5" 13002 18082 0

python3 scripts/summarize_result.py "${OUT_DIR}" \
  "grafana_8.3.4_cve_2022_21713=${OUT_DIR}/vuln_8_3_4.json:1" \
  "grafana_8.3.5_clean_negative=${OUT_DIR}/fix_8_3_5.json:0"
