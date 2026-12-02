#!/usr/bin/env bash
set -euo pipefail

# Deterministic SQLite snapshot and restore via full container stop/start.
# Zero live hot-swap to avoid open file descriptors or stale WAL/SHM frames.
# Usage:
#   sqlite_reset.sh snapshot <container_name> <host_db_path> <snapshot_path>
#   sqlite_reset.sh restore  <container_name> <host_db_path> <snapshot_path> <health_url>

ACTION="${1:?missing action: snapshot|restore}"
CONTAINER="${2:?missing container name}"
DB_PATH="${3:?missing host db path}"
SNAPSHOT_PATH="${4:?missing snapshot path}"
HEALTH_URL="${5:-}"

wait_health() {
  local url="$1"
  if [ -z "$url" ]; then
    return 0
  fi
  for _ in $(seq 1 60); do
    if curl -fsS --max-time 2 "$url" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  echo "ERROR: container ${CONTAINER} did not become healthy at ${url}" >&2
  exit 1
}

case "${ACTION}" in
  snapshot)
    docker stop "${CONTAINER}" >/dev/null
    rm -f "${DB_PATH}-wal" "${DB_PATH}-shm"
    cp -f "${DB_PATH}" "${SNAPSHOT_PATH}"
    docker start "${CONTAINER}" >/dev/null
    wait_health "${HEALTH_URL}"
    ;;
  restore)
    if [ ! -f "${SNAPSHOT_PATH}" ]; then
      echo "ERROR: snapshot not found: ${SNAPSHOT_PATH}" >&2
      exit 1
    fi
    docker stop "${CONTAINER}" >/dev/null
    rm -f "${DB_PATH}-wal" "${DB_PATH}-shm"
    cp -f "${SNAPSHOT_PATH}" "${DB_PATH}"
    docker start "${CONTAINER}" >/dev/null
    wait_health "${HEALTH_URL}"
    ;;
  *)
    echo "Usage: $0 {snapshot|restore} <container> <db_path> <snapshot_path> [health_url]" >&2
    exit 2
    ;;
esac
