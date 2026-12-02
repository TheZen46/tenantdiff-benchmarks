# Gitea Holdout Expectations & Controlled Verification (`1.25.4`)

| Case ID | Scope | Expected Exit Code | Expected Status / Metrics |
| :--- | :--- | :---: | :--- |
| `gitea_1.25.4_clean_negative` | Unmodified `gitea/gitea:1.25.4` (`MIT`) REST `/api/v1/` (17 endpoints: private org/repos/labels, empty hooks/issues/milestones, user/version/settings) | **`0`** | `CONFIRMED == 0`, `INCONCLUSIVE == 0`, `SKIPPED_EMPTY >= 3`, `unverified_ratio == 0.00%` |
| `gitea_1.25.4_controlled_p1_read` | Controlled RBAC/policy misconfiguration: collaborator `read` grant on private `org_alpha/vault-a` (Read IDOR) | **`1`** | `CONFIRMED >= 1` (`TD001` via `C1_CANARY`) |
| `gitea_1.25.4_controlled_p2_write` | Controlled RBAC/policy misconfiguration: collaborator `write` grant + `GET`-paired `PATCH /repos/{org}/{repo}/labels/{id}` under `--allow-mutations` | **`1`** | `CONFIRMED >= 1` (`TD005` `BOLA_MUTATION` via `C4_CAUSAL_WRITE`) |
| `gitea_1.25.4_controlled_p3_bfla` | Controlled RBAC/policy misconfiguration: `Owners` team exposure on declared admin-only `GET /api/v1/orgs/{org}/teams` | **`1`** | `CONFIRMED >= 1` (`TD004` `BFLA_ACTION` via `C3_ADMIN_ONLY`) |

> **Phase D Transparency Note:** `v0.1.0-rc.1` was first run cold (strict blind) against unmodified `Gitea 1.25.4`, producing `0%` FPR (`CONFIRMED=0`) and revealing `INCONCLUSIVE` on unseeded `200 []` `/orgs/org_alpha/hooks`. After adding the generic `SKIPPED_EMPTY` oracle classification in `v0.1.0-rc.2` (no Gitea-specific rules), Gitea `1.25.4` was re-run as a **post-fix (no longer blind)** validation covering Clean Negative plus the three controlled RBAC misconfigurations P1–P3 on unmodified `gitea/gitea:1.25.4`.
