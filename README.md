# tenantdiff-benchmarks

Standalone black-box Tier-1 real-app benchmark harness for [`tenantdiff`](https://github.com/TheZen46/tenantdiff), kept strictly separate from the main `tenantdiff` repository (`ADR-005`).

All target applications run as external black-box Docker containers over local HTTP (`127.0.0.1`) and are exercised only through `tenantdiff record` and `tenantdiff check`:

1. **Grafana OSS (Training #1):** `grafana/grafana:8.3.4` (`CVE-2022-21713` Teams API Read IDOR / metadata leak) vs `grafana/grafana:8.3.5` (clean negative control).
2. **Directus (Training #2):** `directus/directus:10.13.1` with `DB_CLIENT=sqlite3` — clean RBAC multi-tenant FPR check, deterministic SQLite reset (`docker stop -> snapshot restore + -wal/-shm removal -> docker start`), controlled `?fields=*` partial leak, and GET-paired `PATCH` write-BOLA check.
3. **Gitea (`holdout-gitea/`, Holdout Blind — Frozen):** `gitea/gitea:1.25.4` (`MIT`). Locked behind `run_holdout_gitea: false` by default and intended to run **only once cold** after `tenantdiff` `v0.1.0-rc.1` freezes and Grafana/Directus stabilization finishes.

## Running on GitHub Actions

1. Push this directory to a repository (e.g., `https://github.com/TheZen46/tenantdiff-benchmarks`).
2. If `TheZen46/tenantdiff` is still private, add a read-only repository secret `TENANTDIFF_REPO_TOKEN` with `contents:read` access to `TheZen46/tenantdiff`.
3. Dispatch `.github/workflows/benchmark-tier1.yml`:
   - Phase A (Training): `run_holdout_gitea=false`
   - Phase C (Cold Holdout Blind after freeze): `run_holdout_gitea=true`
