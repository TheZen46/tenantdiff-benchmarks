# Gitea Holdout Blind — Pre-Registered Expectations (`1.25.4`)

| Case ID | Scope | Expected Exit Code | Expected Status / Metrics |
| :--- | :--- | :---: | :--- |
| `gitea_clean_negative` | Unmodified `gitea/gitea:1.25.4` (`MIT`) REST `/api/v1/` (private org repos, webhooks, org info, `/api/v1/user`, `/api/v1/version`) | **`0`** | `CONFIRMED == 0`, `unverified_ratio <= 0.20` |
| `gitea_controlled_p1_read` | Controlled REST patch/route misconfiguration (cross-org read / partial field leak) | **`1`** | `CONFIRMED >= 1` (`TD001` or `TD002`) |
| `gitea_controlled_p2_write` | Controlled GET-paired `PATCH`/`DELETE` exact-URL REST route with `--allow-mutations` | **`1`** | `CONFIRMED >= 1` (`TD004`) |
| `gitea_controlled_p3_bfla` | Controlled org admin REST route exposed to low-privilege member/public | **`1`** | `CONFIRMED >= 1` (`TD003` or `TD004`) |
