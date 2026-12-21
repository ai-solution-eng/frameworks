# PGADMIN4 Framework

pgAdmin4 is the leading open-source graphical administration and development platform for PostgreSQL, offering a user-friendly interface (web-based or desktop) for managing databases, writing queries, monitoring, and performing daily database tasks, suitable for both beginners and experts, featuring query tools, schema management, and data viewing, built with Python/Flask and ReactJS. 

# Why do we need it

On AIE software stack today using EzPresto you can:
 - create tables
 - insert into tables

EzPresto does not support
 - create schemas
 - drop tables
 - update tables
 - delete from tables

Using the PGADMIN4 you can literally do anything with full permissions using a UI.

# Pre-requistes to use this

You should have Postgresql deployed and know the IP/Servic Endpoint, port, username and password to connect. 

In the values.yaml below is where you can define the server details.
You can choose not to define too. 

```
  # Inline server definitions (ignore if you point to an existing resource)
  # You can use Helm templates here, e.g. Host: "{{ .Values.example.host }}"
  servers:
    firstServer:
      Name: "Minimally Defined Server"
      Group: "Servers"
      Username: "postgres"
      Host: "postgresql.postgresql.svc.cluster.local"
      Port: "5432"
      SSLMode: "prefer"
      MaintenanceDB: "postgres"
```



# Security / credentials (2026-12-21)

The chart no longer ships hardcoded admin credentials. The old defaults in `pgadmin4/values.yaml` were a site-specific admin email and a weak published default password; both are removed (see git history for the exact former values, which must be treated as compromised).

- **Admin password:** `env.password` is empty by default. On first install the chart generates a random 24-char password and stores it in the release Secret (`<release>-pgadmin4`, key `password`); upgrades reuse the stored value via Helm `lookup`. For GitOps/production, pre-create a Secret and set `existingSecret` (key `password`, see `examples/set-admin-creds.yaml`):
  ```bash
  kubectl create secret generic pgadmin4-password -n <namespace> --from-literal=password="$(openssl rand -base64 24)"
  helm template ... --set existingSecret=pgadmin4-password --set env.email=you@example.com
  ```
  Retrieve a generated password:
  ```bash
  kubectl get secret -n <namespace> <release>-pgadmin4 -o jsonpath='{.data.password}' | base64 -d; echo
  ```
- **Admin login email:** `env.email` is empty by default and falls back to the placeholder `admin@<release>.invalid`. It is the login identity, not a secret; set a real address you control. pgAdmin persists the admin user in its PVC on first boot, so changing these values later does not rename/reset an existing admin. Rotate any previously deployed default login.
- **SSO gate:** the chart now renders an Istio AuthorizationPolicy (`templates/ezua/authorizationpolicy.yaml`) in `istio-system` with `selector.matchLabels: {istio: ingressgateway}`, `provider: oauth2-proxy` and `hosts: [<ezua.virtualService.endpoint>]`, gating the pgAdmin UI/API through the platform SSO. Configure via `ezua.authorizationPolicy`; set `enabled: false` only if you deliberately front it another way.
- **Defaults added for `ezua`:** `ezua.virtualService.endpoint: pgadmin4.${DOMAIN_NAME}`, `ezua.virtualService.istioGateway: istio-system/ezaf-gateway`, and the `authorizationPolicy` block. The endpoint is overridable in site values.
- **Pre-seeded server definitions:** `serverDefinitions` defaults to an example server entry (no password) pointing at `postgresql.postgres-test.svc.cluster.local`; it is not a credential but replace/disable it for your databases. The placeholder `PGADMIN_DEFAULT_SERVER_PASSWORD: your_postgres_password` was removed from `envVarsExtra`; inject real DB secrets with `valueFrom.secretKeyRef`.
- **Packaging:** the tracked `pgadmin4-1.50.0.tgz` was rebuilt from `pgadmin4/` and verified to match the source tree.
