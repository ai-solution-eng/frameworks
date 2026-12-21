# Security notes — AEGIS scan `scan_1ada5f2869fe` remediation

This document records what the 2026-12-21 security wave changed in this repository, why,
what operators of already-deployed instances must rotate, and what remains open. It
accompanies the branch `20261221-frameworks-security-upgrade`.

> **Companion document:** [`CHART-CVE-TRIAGE.md`](CHART-CVE-TRIAGE.md) covers the
> **2026-12-10 chart/image CVE scan** (Jeff's `frameworks_scan.md`: 3,517 CRITICAL
> findings across 55 chart versions), the remediation added for it on this branch, the
> KEV accounting and the justification for the remaining upstream-image findings.
> Sections 1-6 below are the AEGIS **code** scan (`scan_1ada5f2869fe`) record.

The scan itself (AEGIS, code mode, 2026-12-21) reported **191 findings / risk 89.3** with
degraded coverage: Opengrep timed out after 330 s (one rule source never applied),
`govulncheck` was skipped (no `go.mod`), SCA had no dependency manifests to read, and DAST
was off. A follow-up `run_scanner` Trivy pass added 4 duplicate JWT-token findings (195
total: 171 `secret`, 21 `llm_code`, 3 `opengrep`).

## 1. What the scan actually found

Triage of all 195 findings (evidence reports in the wave workspace; not committed):

- **20 critical `AEGIS-SECRET-003` "private key block" findings: all false positives.** Every
  hit is a comment, README snippet, CRD OpenAPI description, or Kafka `NOTES.txt` help text
  with a PEM header and `...`/`<private-key>` placeholder. No private key body exists in
  the scanned source tree. The only key material anywhere in the deliverables is a static
  upstream *demo* SSH host key inside the vendored SeaweedFS sub-chart shipped in the
  Langfuse tarball; the PCAI build patches its Secret template so it renders only when
  `sftp.enabled=true` (SFTP is off), so it is never deployed — see §6. The 5 AEGIS
  remediation "drafts" were boilerplate on those comment/CRD lines and were not applied.
- **171 secret findings** (163 unique file:line): 18 real/hardcoded deployment credentials
  (4 credential sets: Supabase HS256 JWT triad + S3 keys, OpenStreetMap MinIO root pair,
  Dify PCAI overlay S3 pair, Supabase S3 pair), 27 known-public upstream demo defaults,
  91 regex false positives, 35 in old version directories that this wave removed.
- **24 code findings** (`llm_code` + `opengrep`): 8 true positives (SSO account takeover
  by username linking in Langflow and Argilla; missing audience/authorized-party checks;
  Argilla owner-from-`USERNAME` rule; Argilla token cache keyed by raw token; MediaMTX
  error leakage), 7 partial, 9 false positives (SQLAlchemy `db.exec` misread as `eval/exec`;
  env-configured "SSRF" URLs; MediaMTX traversal/prefix/XML/Range paths that were already
  guarded or low-impact).
- **Beyond the scan:** the SSO `AuthorizationPolicy` selectors in Headlamp, Arize Phoenix,
  OpenLit, Dify, Oracle (and the old Langflow charts) did not match the real gateway pods
  (`app=istio-ingressgateway,istio=ingressgateway`), so those gates never attached; the
  old LiteLLM, Open WebUI, Langfuse and Langflow charts carried default credentials and/or
  missing gates; and the old `mediamtx/mediamtx-1.0.0.tar.gz` embedded a
  `scripts/credentials-minio.json` with a live MinIO service-account key pair (not visible
  to a working-tree-only scan).

## 2. Upgraded frameworks (latest upstream, PCAI-adapted)

| Framework | Before | Now | Old versions removed |
|---|---|---|---|
| Open WebUI | chart 16.3.0 / app 0.13.5 | chart **19.3.0** / app **0.14.3** (`open-webui-postgres`, `open-webui/19.3.0/`) | 5.4.0, 7.6.0, 8.12.2, 13.3.1, 15.2.0, 16.0.0-postgres, 16.1.0, 16.2.0, 16.3.0 + 11 archives |
| LiteLLM | chart 0.4.12 / image v1.83.14-stable | chart **1.0.0** / app **v1.114.2** (`litellm`, `litellm-helm/litellm-1.0.0-v1.114.2/`, monolith default, bundled Postgres, external DB supported) | 0.4.10 ×2, 0.4.12 + archives |
| Langfuse | chart 2.2.4-pcai.10 / app 4.75.0 | chart **2.4.1-pcai.1** / app **4.98.0** (`langfuse/langfuse-2.4.1-v4.98.0/`) | 1.5.17, 1.5.18, 1.5.33, 2.2.4 + archives |
| Langflow | chart 0.1.13-sso / app 1.13.0 (plus old 1.10.0 etc.) | chart **0.1.14** / app **1.14.1** (`langflow/0.1.14-sso/`) | 0.1.1–0.1.5, 0.1.10-sso, 0.1.13-sso, 1.10.0 + archives + obsolete Dockerfile |

Why these versions: Langflow 1.0.0–1.10.0 is in the CISA-KEV CVE-2026-9198 chain and 1.13.0
carries Dec-2026 fixes landed in 1.13.1+; LiteLLM 1.83.14 is below the fixes for
CVE-2026-49468 (CVSS 10.0), CVE-2026-59822 (KEV), CVE-2026-136535 and the Dec-2026 GHSA
cluster (fixed 1.108.33 / 1.112.9 / 1.113.7 / 1.114.1); Langfuse 4.75.0 is below 4.82.0
(CVE-2026-134835); Open WebUI 0.13.5 was superseded by 0.14.3. Upstream chart versions
that lag their app release (LiteLLM chart 1.0.0 ships `appVersion 1.104.0`; Langfuse chart
2.4.1 pins 4.98.0 while app 4.101.0 exists) were deliberately overridden/targeted to the
latest application release / latest chart, and the lag is documented in `porting.md`.

### Hardening baked into the ports

- **Open WebUI**: headless bootstrap admin from a generated, lookup-preserved Secret
  (`WEBUI_ADMIN_EMAIL/PASSWORD`, key `admin-password`) closes the empty-DB
  first-signup-becomes-admin race; `DEFAULT_USER_ROLE=pending`, `ENABLE_SIGNUP=false`,
  `ENABLE_LOGIN_FORM=true`, `ENABLE_INITIAL_ADMIN_SIGNUP=false`; local and OIDC signup
  flows are documented; OIDC is off by default and must be enabled with
  `sso.*`/`sso.oidc.*` keys and a real/existing client secret (the old ReadMe's
  `oidc:*` keys were ignored by the chart); the bundled PostgreSQL password and the
  Open WebUI `openaiApiKey` (`0p3n-w3bu!`) are no longer committed; pipelines,
  terminals, tika and ollama are off by default; an optional whole-host
  `ezua.authorizationPolicy` (default off; selector `istio: ingressgateway`) is available.
- **LiteLLM**: no default UI admin password, no default master key, no committed
  `LITELLM_SALT_KEY`, no default database password — master key, salt key, bundled
  PostgreSQL credentials and Redis (opt-in) are generated with `lookup`-or-generate +
  `helm.sh/resource-policy: keep`, or taken from existing Secrets; the old
  `use_x_forwarded_for` / `X-OpenWebUI-User-Email` header-trust block is not carried
  over; an optional whole-host SSO gate (default off; API-key clients stay on the app's
  own auth) is provided; componentized mode routes the gateway/backend/UI paths through
  the VirtualService as well as the default monolith mode.
- **Langfuse**: the 2026-12-15 hardening from `origin/20261215-langfuse-update` is folded
  in (`ezua.vendorLabels.includePods: false`, no committed `LANGFUSE_INIT_*` bootstrap
  credentials); first-signup-becomes-owner is a documented operational step with
  `signUpDisabled` / `LANGFUSE_INIT_*` + `signUpDisabled` hardening paths; gate selector
  correct and no carve-outs; generated salt/encryption/NextAuth/DB/Redis secrets unchanged.
- **Langflow**: no `notPaths` carve-out; MCP "machine door" is opt-in
  (`ezua.mcpVirtualService.enabled: false`); `LANGFLOW_AUTO_LOGIN=false`,
  `LANGFLOW_SKIP_AUTH_AUTO_LOGIN=false`, `LANGFLOW_NEW_USER_IS_ACTIVE=false`,
  `LANGFLOW_ENABLE_SIGNUP=false`; PostgreSQL credentials come from the pre-created
  `langflow-postgres-auth` Secret; the SSO plugin now requires a verified audience
  (`OIDC_AUDIENCE`, default `ua`), binds identities only by `(issuer, sub)` (no
  username/email account adoption), creates JIT users pending by default, and verifies
  issuer/JWKS/expiry/algorithm, a present allowlisted JOSE header `typ`, and the
  audience/authorized-party binding (`azp`-first, default `ua`). Argilla's bridge is the
  one that explicitly rejects service-account tokens and requires both `aud` and `azp`.

## 3. Other frameworks remediated in the same branch

### SSO gate selectors / carve-outs

All AuthorizationPolicy templates now select the live gateway pods
(`matchLabels: {istio: ingressgateway}`, namespace `istio-system`, provider
`oauth2-proxy`): **Headlamp, Arize Phoenix, OpenLit, Dify, Oracle** (previously inert),
plus supabase, argilla, mediamtx, openstreetmap, mongo-express, minio, pgadmin4, n8n,
authentik, open-metadata, langfuse and langflow (already correct). `/api/v1/*`
`notPaths` carve-outs were removed from **Headlamp, Arize Phoenix, OpenLit**; **Supabase**
now exempts only the client API prefixes (`/auth/v1*`, `/rest/v1*`, `/graphql/v1*`,
`/realtime/v1*`, `/storage/v1*`, `/functions/v1*`) and no longer exempts `/pg*`,
`/project/*`, `/studio/*`, `/mcp/*`, `/docs/*`; its VirtualService no longer injects
Studio Basic-auth headers. **n8n** is gated whole-host with narrow webhook-only
`notPaths`; **OpenStreetMap** defaults its gate on; **MinIO** gates the console host
while leaving the S3 API to access keys; **Authentik** gates the admin/initial-setup
paths only (OIDC/SAML endpoints must stay reachable); **OpenMetadata** gates Airflow by
default and leaves the token-API host optional; **MediaMTX** keeps its gateway gate and
its LoadBalancer media service is now opt-in; **Open WebUI** and **LiteLLM** are app-auth
surfaces with optional whole-host gates (default off).

### Hardcoded credentials removed / replaced

- **Supabase**: JWT anon/service keys + HS256 secret, S3 key pair, DB/SMTP/dashboard
  `Admin123.`, Logflare tokens, Realtime `secretKeyBase`, Meta `cryptoKey` and MinIO
  password are gone from `values.yaml`, `supabase-ezapp.yaml` and the rebuilt
  `supabase-0.5.1-pcai.tgz` (the old tarball also carried a `.env` with the JWT triad).
  Defaults are per-block `secretRef`s (`supabase-jwt`, `supabase-db`, …) created by
  `supabase/scripts/generate-secrets.sh`; `templates/validate.yaml` fails closed on
  missing/conflicting literals and on the old compromised values (SHA-256 denylist).
  Raw API prefixes remain gateway-unauthenticated by design (Supabase JWT/RLS auth) —
  keep RLS/Gotrue tight.
- **MediaMTX**: the old `mediamtx-1.0.0.tar.gz` embedded `scripts/credentials-minio.json`
  (a MinIO service-account AccessKey/SecretKey pair for `dc15-0103`); it is removed from
  the rebuilt archive — **rotate that key pair now** (it remains in git history).
  Recordings UI hardened (path/realpath containment, strict Range, 8 MiB XML cap + DTD
  rejection, generic errors, endpoint scheme validation, POST JSON/Origin/64 KiB limit,
  delete audit); anonymous `api` permission removed (Control API needs publish
  credentials); probes switched to TCP; LoadBalancer media service off by default.
- **OpenStreetMap**: MinIO root pair and all demo DB/TM/Nominatim/OAuth/mailer secrets
  removed; the render now fails closed unless both bundled-MinIO root credentials are
  supplied via `scripts/generate-values.sh` (the image otherwise silently falls back to
  `minioadmin/minioadmin`), a SHA-256 denylist rejects the old demo values, and the SSO
  gate is on by default.
- **Dify**: the PCAI overlay's real-looking S3 access/secret pair removed; selector fixed;
  known-public upstream defaults (`difyai123456`, `internalApiKey`, `serverSecretKey`, …)
  are documented with override/rotation guidance rather than silently kept.
- **Mongo Express**: `password123` admin password, cookie and session secrets removed;
  default is an existing Secret (`mongo-express-credentials`) or generated values via
  literal mode; validation rejects old/weak/conflicting config.
- **Harbor**: `Harbor12345` admin password removed (existing Secret
  `harbor-core-credentials` by default, or generated), internal DB password and
  `secretKey` generated/persisted or existing Secrets. The previous 1.17.0 dir/tarball
  (which carried `Harbor12345` and other upstream demo defaults) was removed from the
  branch; it remains in git history. Harbor uses its own `db_auth` login and has no
  platform SSO/OIDC gate — see §6.
- **MinIO**: root credentials generated/persisted (or existing Secret); console gated.
- **pgAdmin4**: hardcoded admin email/password removed (random 24-char persisted or
  existing Secret); added the missing `ezua` block and gate.
- **n8n**: basic-auth user/password and encryption key generated/persisted or existing
  Secret; image pinned `n8nio/n8n:2.50.17`; gate added.
- **Authentik**: `secret_key` and DB passwords generated/persisted Secrets; admin path
  gate.
- **OpenMetadata**: one generated/persisted credentials Secret for roots/users/Airflow/
  Fernet/API/JWT; MySQL init no longer embeds credentials; legacy Secrets adopted.
- **Weaviate**: anonymous access disabled, generated API key + admin user; fail-closed
  config guards.
- **Qdrant**: `apiKey: true` default with generated key Secret (also fixes a pre-existing
  crash of the `apiKey.valueFrom` path); test pod reads the key.
- **Appsmith**: DB/Redis passwords and keys generated/persisted or existing Secrets;
  signup disabled.
- **Argo CD**: stray undeclared `charts/grafana-agent` removed (it rendered a privileged
  DaemonSet/ClusterRole by default and broke lint); `Chart.yaml` version aligned to the
  already-packaged 7.8.28 (was 7.8.26); admin/OIDC/RBAC guidance + optional gate snippet
  documented; no gate by default (API/CLI clients).
- **Flowise**: DB/Redis `flowise` passwords replaced with generated/persisted Secrets;
  encryption key generated when empty; external Redis Secret template added.
- **Headlamp / Arize Phoenix / OpenLit / Oracle**: selector + carve-out fixes; Phoenix
  `super_secret_password` replaced by a generated Secret; OpenLit privileged controller
  DaemonSet is off by default and the collector host is inside the SSO policy; Oracle
  `prueba123` replaced by a generated/existing Secret and `:latest` flagged.
- **Argilla**: SSO bridge rebuilt around the real gateway token (Keycloak **ID token**:
  `aud=azp=ua`, payload `typ=ID`): requires `aud` and `azp`, rejects service-account
  tokens, binds users only by `(issuer, sub)` (`pcai-sso-<hash>` usernames, never adopts
  the built-in `argilla` owner), removes the `USERNAME` owner rule, role sync is opt-in
  and reads only client roles on the configured client, workspaces are allowlisted, cache
  is keyed by `sha256(token)` with LRU/TTL, and the issuer is validated before any
  outbound request.

## 4. Rotate these on already-deployed instances

Fixing the chart does not un-leak a credential that is already deployed or was committed.
Treat everything below as compromised; the repositories keep the old values in git history.

| Where | Rotate |
|---|---|
| Supabase (any deployment from old defaults) | JWT signing secret + anon/service keys, DB/SMTP/dashboard passwords, S3 key pair, Logflare tokens, Realtime `secretKeyBase`, Meta `cryptoKey`, MinIO password |
| MediaMTX | MinIO service-account key pair that was in `scripts/credentials-minio.json` (dc15-0103); RTSP/publish password if the default was used |
| OpenStreetMap | MinIO root pair, PostgreSQL/MinIO/Nominatim/TM/OAuth/mailer credentials from the old demo values |
| Dify | S3 access/secret pair that was in `values-pcai.yaml`; Dify upstream-default keys if exposed |
| Mongo Express | MongoDB admin password, cookie/session secrets |
| MongoDB (18.6.31 chart) | the chart still ships the upstream demo root password `password123`; override it in values or change it after deploy |
| Harbor | admin password, internal DB password, `secretKey`, registry credentials (including anything deployed from the removed 1.17.0 chart) |
| MinIO | root user/password |
| pgAdmin4 | admin email/password and any stored server passwords |
| n8n | basic-auth password, encryption key (preserve the old key during migration), DB password; a live n8n release on the lab cluster carried site-specific values with a demo password and a weak static encryption key — rotate all three and remove the site overlay |
| Authentik | `secret_key`, DB password |
| OpenMetadata | root/DB/Fernet/Airflow/API/JWT credentials + the default admin login |
| Weaviate / Qdrant | API keys (new generated keys take effect on upgrade; old anonymous/no-key access ends) |
| Appsmith / Flowise | DB/Redis passwords, encryption/keys |
| Argo CD | admin password if the generated initial secret was ever exposed |
| LiteLLM | master key, UI password, `LITELLM_SALT_KEY`, PostgreSQL password, any Langfuse/OpenAI keys in environment variables |
| Open WebUI | bootstrap admin password (read from `<fullname>-admin`), PostgreSQL password, OIDC client secret, OpenAI/MLIS keys |
| Langfuse | first admin account, salt/encryption/NextAuth secrets, DB/Redis/ClickHouse passwords, public/secret API keys |
| Langflow | secret key, superuser password, PostgreSQL password, NVIDIA key, Keycloak client secret, API keys |
| Argilla | owner password/API key, JWT signing key, Keycloak client secret |
| Arize Phoenix | bundled PostgreSQL password (`postgres` upstream default) and the old `super_secret_password` if ever deployed with it |

## 5. Verification performed

- `helm lint` and `helm template` (with `ezua.virtualService.endpoint` substituted) for
  every new/modified chart source and rebuilt archive. All pass except two by-design
  cases: the Langfuse **source** directory has no vendored `charts/` (dependencies live in
  the tarball; the tarball renders with the ClickHouse operator CRDs or
  `--set clickhouse.crdCheck=false`), and **OpenStreetMap** default values fail the render
  on purpose until MinIO root credentials are supplied (or `s3.provider: aws`).
- Rendered AuthorizationPolicies were checked for `selector.matchLabels: {istio:
  ingressgateway}`; rendered manifests and changed sources were grepped for the old
  default credentials — none of the replaced defaults remain. Known-public upstream demo
  defaults remain in Dify (documented) and in Arize Phoenix's bundled PostgreSQL
  (`postgres` password; documented, now behind the SSO gate); Dify's rendered ConfigMap
  still carries upstream *example comments*.
- Langflow SSO and Argilla SSO were exercised with signed RS256 ID-token/access-token
  fixtures and negative cases (bad issuer/audience/azp/typ/exp/signature, service-account
  tokens, unknown kid); MediaMTX path/Range/XML/CSRF/body-limit tests; Supabase
  `generate-secrets.sh` signs and verifies its JWTs before printing; validation
  templates fail closed on old/weak/conflicting values.
- Two independent review passes (factual-integrity and adversarial security) were run on
  the fresh changes; their findings were addressed or are listed below.

## 6. Residual risks (accepted / follow-ups)

- **No live-cluster smoke test** was run from this sandbox. Charts were rendered and
  linted; upgrade paths (new Secrets, image tags, migration hooks, OIDC flows) must be
  verified on a lab cluster before customer rollout. Deployed units still run the old
  versions until the new charts are imported/released.
- **Old versions remain in git history and in any already-published tarballs/ChartMuseum.**
  Removing them from the branch does not recall copies; purge history and delete old
  chart versions from ChartMuseum per platform policy.
- **SSO is authentication, not authorization.** The platform `oauth2-proxy` admits any
  Keycloak account (including pending/unapproved ones). Group/role gating in
  `oauth2-proxy` or the realm remains a platform-level control. First-user bootstrap
  races are closed by default for Open WebUI (generated admin), but Langfuse still lets
  the first signup claim the first account — claim it immediately or set
  `signUpDisabled` + bootstrap via `LANGFUSE_INIT_*`.
- **No platform SSO gate (app auth only, by design for API/CLI surfaces):** Appsmith,
  Argo CD, Flowise, Qdrant, Weaviate, Harbor (`db_auth`), MinIO's S3 API host, plus Open
  WebUI and LiteLLM above. Their own login/API keys are the gate — keep them strong and
  restrict network exposure.
- **Arize Phoenix** bundled PostgreSQL keeps the upstream demo credentials (`postgres` /
  `phoenix`); override them or use an external database, and rotate on existing installs.
  The Phoenix admin password is generated (`phoenix-admin-password` Secret).
- **Langfuse SeaweedFS demo SSH key:** the vendored sub-chart template still contains the
  upstream demo private-key literal, but the PCAI build guards the Secret on
  `sftp.enabled` so it is not rendered in the default (all-in-one, SFTP-off) deployment.
  Replace the key before enabling SFTP.
- **MediaMTX recordings UI** has gateway authentication only (no per-user/group ACL):
  any authenticated user can list/download/delete recordings, and direct in-cluster
  access to the pod bypasses the gateway. Deletes are audit-logged; add NetworkPolicy /
  role-scoped deletion if recordings are sensitive.
- **Supabase** requires `scripts/generate-secrets.sh --apply` (or literal values /
  custom Secrets) before first start; a bare `helm install` renders but pods fail closed
  until the Secrets exist. **OpenStreetMap** requires `scripts/generate-values.sh`
  (or the equivalent values) before render — the default values now fail the render by
  design rather than starting MinIO with known defaults. Its raw API prefixes remain outside the SSO gate by design —
  Supabase RLS/Gotrue config is the authorization boundary.
- **Open WebUI / LiteLLM** are not behind the platform SSO gate by default (optional
  `ezua.authorizationPolicy.enabled` is provided, default off). Their app auth (OIDC /
  bootstrap admin; master key / API keys) is the gate — keep those credentials rotated.
- **Langflow machine door** is off by default; if enabled it is an SSO-less `/api/` host
  protected only by Langflow API keys. Keep it private.
- **Dify known-public upstream defaults** (`internalApiKey`, `serverSecretKey`,
  `postgresPassword`, sandbox/plugin keys) remain for component agreement; override them
  in any real deployment. **MongoDB 18.6.31** likewise keeps the upstream demo root
  password `password123` (outside this wave's credential scope); override/rotate it. Reference-only artifacts that were not hardened remain in the
  tree (`authentik/authentik-2026.2.1.tgz`, `open-metadata/openmetadata-1.2.4.tgz`,
  `weaviate/weaviate-17.4.2.tar.gz` (anonymous access enabled), old Nemo copies) and in
  git history; do not import them. Harbor 1.17.0 was removed.
- **Argilla** users previously linked by `preferred_username` are not migrated to the
  new `(issuer, sub)`-bound accounts; reassign their items. Role sync needs a Keycloak
  client-roles mapper in the ID token.
- **Pre-existing chart quirks left alone:** Harbor's default render includes an upstream
  `test-harbor-ingress` Ingress alongside its VirtualService; MediaMTX's `.tar.gz` still
  carries legacy `scripts/` (an RTSP `password` fallback and internal hostnames) minus the
  removed credentials file (the `.tgz` is clean — prefer it); OpenStreetMap's
  `tiler-imposm` Service selector does not match its StatefulSet.
- **AEGIS re-scan** will still surface vendored upstream test fixtures, README/CRD
  examples and known-public defaults; those classes are documented in the triage report.
  No `.aegisignore` was added to hide them. Opengrep's 330 s timeout means the SAST rule
  pack was incomplete — re-run with a longer budget or split targets to close that gap.
