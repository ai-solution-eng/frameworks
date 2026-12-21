# Supabase for Kubernetes with Helm

This directory contains the configurations and scripts required to run Supabase inside a Kubernetes cluster.

## Disclamer

We use [supabase/postgres](https://hub.docker.com/r/supabase/postgres) to create and manage the Postgres database. This permit you to use replication if needed but you'll have to use the Postgres image provided Supabase or build your own on top of it. You can also choose to use other databases provider like [StackGres](https://stackgres.io/) or [Postgres Operator](https://github.com/zalando/postgres-operator).

For the moment we are using a root container to permit the installation of the missing `pgjwt` and `wal2json` extension inside the `initdbScripts`. This is considered a security issue, but you can use your own Postgres image instead with the extension already installed to prevent this. We provide an example of `Dockerfile`for this purpose, you can use [ours](https://hub.docker.com/r/tdeoliv/supabase-bitnami-postgres) or build and host it on your own.

The database configuration we provide is an example using only one master. If you want to go to production, we highly recommend you to use a replicated database.

## PCAI credential hardening

**This chart ships no working credentials.** All credential blocks in
`values.yaml` are empty and reference pre-created Kubernetes Secrets through
`secret.*.secretRef` (default prefix `supabase-*`). If those Secrets are
missing, pods fail closed in `CreateContainerConfigError`; `helm template` and
`helm lint` pass without them. Shared secrets from earlier revisions
(the old demo DB/SMTP/dashboard password, JWT triad/secret, S3 key pair, Logflare tokens,
Realtime/Meta keys) are treated as compromised: `templates/validate.yaml`
rejects them and any deploy that used them must rotate (exact list in
[PORTING.md](./PORTING.md#credential-rotation-required-for-any-existing-deployment)).

Generate fresh secrets (signed and verified HS256 anon/service_role JWTs +
random DB/SMTP/dashboard/minio/S3/analytics/realtime/meta values):

```sh
# Secret-ref mode (default; creates supabase-jwt, supabase-db, ... in the namespace)
bash scripts/generate-secrets.sh --namespace supabase --apply

# Literal-values mode (chart creates its Secrets; the output contains live
# credentials - write it with --values-out to a mode-600 file and do not commit)
bash scripts/generate-secrets.sh --mode values --values-out values-secrets.yaml
```

Do not set both `secretRef` and literal values for a block; render fails with
an actionable message. `supabase-ezapp.yaml` embeds the same safe defaults, so
run the script (for namespace `supabase`) **before**
`kubectl apply -f supabase-ezapp.yaml`. See [PORTING.md](./PORTING.md) for the
Secret/keys table, gateway SSO/admin-surface changes and rotation checklist.

## Usage example

> For this section we're using Minikube and Docker to create a Kubernetes cluster


1. Create a cluster with Minikube:

    ```bash
    minikube start --driver=docker
    minikube addons enable ingress
    echo "$(minikube ip)     supabase.local" | sudo tee -a /etc/hosts > /dev/null
    ```

2. Add the Supabase Helm repository:

    ```bash
    helm repo add supabase https://supabase-community.github.io/supabase-kubernetes
    ```
  
3. Provide credentials and install Supabase (the chart no longer ships working
   defaults; see "PCAI credential hardening" above):

    ```bash
    bash scripts/generate-secrets.sh --namespace default --secret-prefix supabase --apply
    helm install demo ./supabase --namespace default
    ```
   (The default `secretRef`s use the `supabase-*` prefix, so
   `--secret-prefix supabase` works for any release name. If you pick a different
   prefix, create it with `--values-out <file>` and pass the snippet with `-f <file>`;
   or use `--mode values --values-out values-secrets.yaml` and `-f values-secrets.yaml`.)

4. The first deployment can take some time to complete (especially auth service). You can view the status of the pods using:

    ```bash
    kubectl get pod -l app.kubernetes.io/instance=demo
    
    NAME                                      READY   STATUS    RESTARTS      AGE
    demo-supabase-analytics-xxxxxxxxxx-xxxxx  1/1     Running   0             47s
    demo-supabase-auth-xxxxxxxxxx-xxxxx       1/1     Running   0             47s
    demo-supabase-db-0-xxxxxxxxxx-xxxxx       1/1     Running   0             47s
    demo-supabase-functions-xxxxxxxxxx-xxxxx  1/1     Running   0             47s
    demo-supabase-imgproxy-xxxxxxxxxx-xxxxx   1/1     Running   0             47s
    demo-supabase-kong-xxxxxxxxxx-xxxxx       1/1     Running   0             47s
    demo-supabase-meta-xxxxxxxxxx-xxxxx       1/1     Running   0             47s
    demo-supabase-realtime-xxxxxxxxxx-xxxxx   1/1     Running   0             47s
    demo-supabase-rest-xxxxxxxxxx-xxxxx       1/1     Running   0             47s
    demo-supabase-storage-xxxxxxxxxx-xxxxx    1/1     Running   0             47s
    demo-supabase-studio-xxxxxxxxxx-xxxxx     1/1     Running   0             47s
    demo-supabase-vector-xxxxxxxxxx-xxxxx     1/1     Running   0             47s
    ```

5. Open Supabase Studio in your browser: http://supabase.local

   Studio is protected by platform SSO (`oauth2-proxy`) at the gateway and by
   Kong dashboard basic-auth. Use the `secret.dashboard.username/password` you
   generated with `scripts/generate-secrets.sh` (there is no default password;
   the old upstream demo-password note is obsolete).

6. Uninstall Supabase example:

    ```bash
    helm uninstall demo
    minikube delete
    sudo sed -i '/[[:space:]]supabase\.local$/d' /etc/hosts
    ```

## Customize

You should consider to adjust the following values in `values.yaml`:

- `RELEASE_NAME`: Name used for helm release
- `STUDIO.EXAMPLE.COM` URL to Studio

If you want to use mail, consider to adjust the following values in `values.yaml`:

- `SMTP_ADMIN_MAIL`
- `SMTP_HOST`
- `SMTP_PORT`
- `SMTP_SENDER_NAME`

### JWT Secret

JWT keys are supplied either through `secret.jwt.secretRef` (default:
`supabase-jwt`) or as literal values with `secret.jwt.secretRef: ""`. The
recommended generator creates a random JWT secret and an HS256-signed
`anon`/`service_role` pair (and verifies the signatures):

```sh
bash scripts/generate-secrets.sh --namespace supabase --apply          # secretRef mode
bash scripts/generate-secrets.sh --mode values                         # literal values
```

If you generate them yourself:

```yaml
secret:
  jwt:
    secretRef: ""          # clear the default secretRef to use literals
    anonKey: <new-anon-jwt>
    serviceKey: <new-service-role-jwt>
    secret: <jwt-secret>   # >= 32 chars; openssl rand 64 | base64
```

> The render-time validation rejects the compromised values from earlier chart
> revisions and checks HS256/role/expiry; it cannot verify the HMAC signature -
> the helper script does. You can also use the
> [JWT Tool](https://supabase.com/docs/guides/self-hosting/docker#generate-and-configure-api-keys).

### SMTP Secret

SMTP credentials default to `secret.smtp.secretRef: supabase-smtp` (keys `username`, `password`). Mail sending is disabled by default (`GOTRUE_EXTERNAL_EMAIL_ENABLED: "false"`); replace the generated placeholder SMTP values before enabling mail. Literal mode requires `secret.smtp.secretRef: ""`:

```yaml
secret:
  smtp:
    username: <your-smtp-username>
    password: <your-smtp-password>
```

### DB Secret

DB credentials default to `secret.db.secretRef: supabase-db` (keys `password`, `database`). Literal mode requires `secret.db.secretRef: ""`:

```yaml
secret:
  db:
    password: <db-password>
    database: <supabase-database-name>
```

The secret can be created with kubectl via command-line:

> If you depend on database providers like [StackGres](https://stackgres.io/), [Postgres Operator](https://github.com/zalando/postgres-operator) or self-hosted Postgres instance, fill in the secret above and modify any relevant Postgres attributes such as port or hostname (e.g. `PGPORT`, `DB_HOST`) for any relevant deployments. Refer to [values.yaml](values.yaml) for more details.

### Dashboard secret

Studio is behind the platform SSO gate at the gateway, and Kong dashboard
basic-auth uses `secret.dashboard.username/password` behind it. Supply them via
`secret.dashboard.secretRef` (default: `supabase-dashboard`) or literal values
(`secret.dashboard.secretRef: ""`). There is no default password; generate one
with `scripts/generate-secrets.sh`. The VirtualService no longer injects the
Basic credential at the edge, so the browser prompts for the Kong dashboard
credentials after SSO.

```yaml
secret:
  dashboard:
    secretRef: ""          # literal mode (keep the default secretRef for secret mode)
    username: supabase
    password: <generated-password>
    openAiApiKey: ""       # optional
```

### Analytics secret

A new logflare secret API key is required for securing communication between all of the Supabase services. Defaults to `secret.analytics.secretRef: supabase-analytics`; use `scripts/generate-secrets.sh` (or literal mode with `secret.analytics.secretRef: ""`).

```yaml
secret:
  analytics:
    publicAccessToken: "your-super-secret-and-long-logflare-key-public"
    privateAccessToken: "your-super-secret-and-long-logflare-key-private"
```

### S3 secret

Defaults to `secret.s3.secretRef: supabase-s3` (keys `keyId`, `accessKey`) and `secret.minio.secretRef: supabase-minio` (bundled MinIO root `user`, `password`). Use `scripts/generate-secrets.sh`; literal mode requires each block's `secretRef: ""`. Supabase storage supports the use of S3 object-storage. To enable S3 for Supabase storage:

1. Set S3 key ID and access key:
  ```yaml
   secret:
    s3:
      keyId: your-s3-key-id
      accessKey: your-s3-access-key
  ```
2. Set storage S3 environment variables:
  ```yaml
  storage:
    environment:
      # Set S3 endpoint if using external object-storage
      # GLOBAL_S3_ENDPOINT: http://minio:9000
      STORAGE_BACKEND: s3
      GLOBAL_S3_PROTOCOL: http
      GLOBAL_S3_FORCE_PATH_STYLE: true
      AWS_DEFAULT_REGION: stub
  ```
3. (Optional) Enable internal minio deployment
  ```yaml
  minio:
    enabled: true
  ```

## How to use in Production

We didn't provide a complete configuration to go production because of the multiple possibility.

But here are the important points you have to think about:

- Use a replicated version of the Postgres database.
- Add SSL to the Postgres database.
- Add SSL configuration to the ingresses endpoints using either the `cert-manager` or a LoadBalancer provider.
- Change the domain used in the ingresses endpoints.
- Generate a new secure JWT Secret.

### Migration

Migration from local development is made easy by adding migration scripts at `db.config` field. This will apply all of the migration scripts during the database initialization. For example:

```yaml
db:
  config:
    20230101000000_profiles.sql: |
      create table profiles (
        id uuid references auth.users not null,
        updated_at timestamp with time zone,
        username text unique,
        avatar_url text,
        website text,

        primary key (id),
        unique(username),
        constraint username_length check (char_length(username) >= 3)
      );
```

To make copying scripts easier, use this handy bash script:

```bash
#!/bin/bash

for file in $1/*; do
  clipboard+="    $(basename $file): |\n"
  clipboard+=$(cat $file | awk '{print "      "$0}')
  clipboard+="\n"
done

echo -e "$clipboard"
```

and pipe it to your system clipboard handler:

```shell
# Using xclip as an example
./script.sh supabase/migrations | xclip -sel clipboard
```

## Troubleshooting

### Ingress Controller and Ingress Class

Depending on your Kubernetes version you might want to fill the `className` property instead of the `kubernetes.io/ingress.class` annotations. For example:

```yml
kong:
  ingress:
    enabled: 'true'
    className: "nginx"
    annotations:
      nginx.ingress.kubernetes.io/rewrite-target: /
```

### Testing suite

Before creating a merge request, you can test the charts locally by using [helm/chart-testing](https://github.com/helm/chart-testing). If you have Docker and a Kubernetes environment to test with, simply run:

```shell
# Run chart-testing (lint)
docker run -it \
  --workdir=/data \
  --volume $(pwd)/charts/supabase:/data \
  quay.io/helmpack/chart-testing:v3.7.1 \
  ct lint --validate-maintainers=false --chart-dirs . --charts .
# Run chart-testing (install)
docker run -it \
  --network host \
  --workdir=/data \
  --volume ~/.kube/config:/root/.kube/config:ro \
  --volume $(pwd)/charts/supabase:/data \
  quay.io/helmpack/chart-testing:v3.7.1 \
  ct install --chart-dirs . --charts .
```

### Version compatibility

#### `0.0.x` to `0.1.x`

* `supabase/postgres` is updated from `14.1` to `15.1`, which warrants backing up all your data before proceeding to update to the next major version.
* Intialization scripts for `supabase/postgres` has been reworked and matched closely to the [Docker Compose](https://github.com/supabase/supabase/blob/master/docker/docker-compose.yml) version. Further tweaks to the scripts are needed to ensure backward-compatibility.
* Migration scripts are now exposed at `db.config`, which will be mounted at `/docker-entrypoint-initdb.d/migrations/`. Simply copy your migration files from your local project's `supabase/migration` and populate the `db.config`.
* Ingress are now limited to `kong` & `db` services. This is by design to limit entry to the stack through secure `kong` service.
* `kong.yaml` has been modified to follow [Docker kong.yaml](https://github.com/supabase/supabase/blob/master/docker/volumes/api/kong.yml) template.
* `supabase/storage` does not comes with pre-populated `/var/lib/storage`, therefore an `emptyDir` will be created if persistence is disabled. This might be incompatible with previous version if the persistent storage location is set to location other than specified above.
* `supabase/vector` requires read access to the `/var/log/pods` directory. When run in a Kubernetes cluster this can be provided with a [hostPath](https://kubernetes.io/docs/concepts/storage/volumes/#hostpath) volume.
