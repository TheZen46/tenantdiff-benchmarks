# Gitea Holdout Blind (Frozen v0.1 Protocol)

This directory implements the **Anti-Leakage Holdout Blind** specification from `tenantdiff` (`docs/design/04-benchmark-plan.md` §3).

## Rules

1. **Isolation (Phase A):** Do NOT unlock or run this harness while tuning heuristics or oracle logic on Grafana or Directus.
2. **Pre-Registration (Phase B):** `tenantdiff.yaml` and `EXPECTED_MATRIX.md` are frozen *before* running `run_gitea_holdout.sh` against a live Gitea instance.
3. **Cold Single Run (Phase C):** Execute once via GitHub Actions `workflow_dispatch` with `run_holdout_gitea=true` against a frozen `tenantdiff` tag/commit (`v0.1.0-rc.1`).
4. **Honest Reporting (Phase D):** Publish raw outputs (`results/gitea-holdout/summary.json` and `summary.md`) verbatim. Zero ad-hoc rules or path-specific overrides may be added to `tenantdiff` after viewing Gitea results.

> Note: `CVE-2026-20750` is explicitly excluded from v0.1 scope because Gitea org project boards are served on HTML Web UI routes (`_csrf`), not `/api/v1/` JSON REST endpoints.
