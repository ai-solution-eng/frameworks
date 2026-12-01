# NeMo Helix on HPE PCAI (AIE 1.12.1) - import package v0.3.2

Wrapper Helm chart that imports NVIDIA NeMo Helix 0.10.0, with the NeMo Studio
UI, as a custom framework on PCAI for LLM fine-tuning.

Status: drafted against the real nemo-helix-0.10.0 chart but NOT yet rendered or
installed. Step 2 below is the first real test.

## Contents

    nemo-helix-pcai/              wrapper chart
      Chart.yaml                  version 0.3.2, declares + vendors the subchart
      values.yaml                 SSO, GPU profiles, storage, AIE integration
      charts/nemo-helix-0.10.0.tgz  upstream chart, vendored (no NGC access needed)
      templates/
        _hpe-ezua.tpl             AIE monitoring labels
        ezua/virtualService.yaml  application endpoint
        ezua/authpolicy.yaml      optional gateway SSO gating (off by default)
        pvc-check-job.yaml        post-install shared-PVC write check
    ezappconfig-nemo-helix-template.yaml   AIE import descriptor
    01-prereqs.sh                 namespace + NGC secrets
    02-verify-and-package.sh      render, check names, package

## Run order

1. `export NGC_API_KEY=nvapi-...` then `./01-prereqs.sh`
   Creates namespace `nemo-helix` with secrets `ngc-api` (key `NGC_API_KEY`) and
   `nvcrimagepullsecret`. Needs kubectl access; does not need helm.

2. Set `admin_email` (step 3 below), then `./02-verify-and-package.sh`
   Lints, renders, checks the names the templates depend on and that a real
   admin_email is set, then packages `nemo-helix-pcai-0.3.2.tgz`.
   Needs helm 3 only - no cluster, no NGC.

3. Set `admin_email` in ONE place: `nemo-helix-pcai/values.yaml`, under
   `nemo-helix.platformConfig.auth.admin_email`. Use the exact email you log in
   to AIE with - the platform-seed job grants PlatformAdmin to the Keycloak
   identity that matches it. The EzAppConfig deliberately does not set it,
   because its values override the chart's at import time.

   Step 2 refuses to package while the placeholder is there, so set this first
   and re-run it.

4. Add the redirect URIs to Keycloak (see below).

5. Import into AIE: Tools & Frameworks -> Import Framework, upload the tarball
   and a logo, and paste the `values` block from the EzAppConfig template.
   Or use the BYOA `api/tooling/bootstrap.sh install`.

   Watch with `kubectl get ezappconfigs ezappconfig-nemo-helix -w`. If the tile's
   Open button does nothing, check the controller logs in `ezapp-system`.

## Keycloak

AIE hands imported apps an embedded OIDC client through `${OIDC_CLIENT_ID}`,
`${OIDC_CLIENT_SECRET}` and `${OIDC_DOMAIN}`, so no client needs creating by
hand. The realm is `UA` and Keycloak is at `https://keycloak.<DOMAIN_NAME>/`
(admin password: `kubectl get secret admin-pass -n keycloak -o jsonpath='{.data.password}' | base64 -d`).

Add to the `ua` client's Valid Redirect URIs:

    https://nemo-helix.<DOMAIN_NAME>/oauth2/callback
    https://nemo-helix.<DOMAIN_NAME>/*

Skipping this breaks SSO and forces a second login.

Open risk: the embedded `ua` client is confidential (it has a secret), but
Studio login does not support the confidential broker yet and needs a public
client. If Studio login fails, create a dedicated public client `nemo-helix` in
the UA realm using Authorization Code + PKCE, enable the device flow for the
`nemo` CLI, and point `client_id` at it.

## Things that are easy to get wrong

- The vendored subchart must be BOTH present in `charts/` and declared in the
  `dependencies:` block of Chart.yaml, with matching versions. Vendoring alone
  fails `helm lint` ("chart metadata is missing these dependencies"); declaring
  alone fails on import, because the AIE importer never runs
  `helm dependency build`. Script step 2 checks both.
- `admin_email` is set in values.yaml only. The EzAppConfig `values` block
  overrides chart values at import time, so a placeholder left there would win
  over a correct value in values.yaml. Script step 8 checks both.
- Release name must be `nemo-helix`. The chart derives service and PVC names
  from it, and values.yaml hardcodes `nemo-helix-envoy` and
  `nemo-helix-core-storage` to match. Script step 7 catches a mismatch.
- The VirtualService must point at `nemo-helix-envoy`, not `nemo-helix-api`.
  With auth enabled the chart's own routing helper returns the Envoy service;
  routing to the API bypasses NeMo Helix's auth gateway.
- The GPU execution profile must be named `default`. automodel, unsloth and rl
  all set `default_training_execution_profile: default`, so a job that omits
  `training.execution_profile` looks for `gpu/default`.
- The `nemo` CLI must be v0.8.0 or newer to authenticate against a v0.8+ server.
- Keep the generated `nemo-helix-api-env` secret. It holds the platform secrets
  encryption key, it is not recreated on upgrade, and existing encrypted secrets
  will not decrypt without it. Back it up after install.
- The Hugging Face token for gated Llama weights is a platform secret registered
  after install, not a Helm value.

## Still open

- B300 node label, once those nodes exist.
- Whether AIE needs `ezua.authorizationPolicy.enabled: true` for the tile to
  work. Start with it off and let NeMo Helix handle login.
- Whether the HPE BYOA repo's own `ezua/authpolicy.yaml` differs from the
  standard Istio shape used here. Prefer theirs if so.
- Whether the subchart's pods can carry the `hpe-ezua` labels, which AIE
  Resource Management and Pod Health monitoring need.
