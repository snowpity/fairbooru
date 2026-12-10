# Manual Unraid deployment

This runbook describes the repository's manual deployment path; it does not mean
that a host, Caddy route, GitHub Environment, or release has been configured.
The development target is `/fairbooru` at `https://marefairdev.org`. Production
is intentionally unavailable until a separate host, runner, and protected
GitHub Environment are configured.

## What the workflow does

`.github/workflows/deploy.yml` runs only on `workflow_dispatch`, accepts
`development` or `production`, and rejects any ref other than `master`. The
build runs on GitHub-hosted runners and checks out the exact dispatched
`github.sha`. It publishes the app, web, and media-processor images to GHCR,
with tags unique to the commit, workflow run, and attempt, then passes their
immutable digests to the deploy job. It never deploys a floating tag or fetches
a newer `master` during deployment. Existing CI and tag build workflows are
independent.

The development deploy uses the repository-level self-hosted runner named and
labelled `fairbooru-dev`, the GitHub Environment `development`, Compose project
`fairbooru-dev`, and persistent state under
`/mnt/user/appdata/fairbooru-dev`. The runner's Docker socket is used by the
workflow; it is not mounted into Fairbooru's app, web, or media-processor
containers. The runner must see that same persistent path. The deployment
script uses a filesystem lock as a second serialization guard.

The workflow reads application settings from the host-managed
`/mnt/user/appdata/fairbooru-dev/.env`. It does not write or print those values.
The release manifest and generated Compose files contain image digests and
release metadata, not application credentials. The appdata directory must
already exist; `.env` is not created by the workflow.

## GitHub setup

| GitHub Environment | Required variables or secrets                                                                                                                                                                                                                                                         |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `development`      | None. The workflow uses fixed development paths and the host `.env`; do not put application secrets in GitHub.                                                                                                                                                                        |
| `production`       | `FAIRBOORU_PRODUCTION_ENABLED=true`, `FAIRBOORU_PRODUCTION_RUNNER_READY=true`, `FAIRBOORU_PRODUCTION_DEPLOY_DIR=/mnt/user/appdata/<chosen-production-directory>`, and `FAIRBOORU_PRODUCTION_BASE_PATH=/<chosen-normalized-path>`. No production values are configured by this change. |

Configure the `production` Environment with required reviewers and restrict its
deployment branches to `master` **before** setting the production variables.
The production deploy job requires a separate self-hosted runner with the
`fairbooru-production` label. `FAIRBOORU_PRODUCTION_RUNNER_READY` is an explicit
operator gate, not proof that the runner exists. Until the host, runner,
appdata `.env`, variables, and Environment protection are deliberately set,
the production preflight fails closed; it never falls back to development.
There is no runner-registration token or application secret in the workflow.
GHCR uses the run-scoped `GITHUB_TOKEN`.

The already-registered development runner is expected to use the exact
`fairbooru-dev` name and label and to have
`/mnt/user/appdata/fairbooru-dev` mounted. Before a manual dispatch, confirm in
**Settings → Actions → Runners** that it is online and idle. This runbook and
workflow do not modify the runner or the live Unraid host.

## Development host `.env`

Create this file outside Git at
`/mnt/user/appdata/fairbooru-dev/.env`, using the organization's secret manager
for secret values. The workflow preflight requires the following keys exactly
once and rejects empty values:

| Key                                                        | Expected format                                                      |
| ---------------------------------------------------------- | -------------------------------------------------------------------- |
| `APP_ORIGIN`                                               | `https://marefairdev.org` (origin only; no path)                     |
| `FAIRBOORU_BASE_PATH`                                      | `/fairbooru`                                                         |
| `SECRET_KEY_BASE`                                          | A strong, randomly generated Phoenix release secret                  |
| `DATABASE_URL`                                             | `ecto://<PGUSER>:<URL-encoded-password>@postgres:5432/<PGDATABASE>`  |
| `PGUSER`, `PGPASSWORD`, `PGDATABASE`                       | Matching credentials/database for the Compose `postgres` service     |
| `SITE_DOMAINS`                                             | `marefairdev.org`                                                    |
| `CDN_HOST`                                                 | `marefairdev.org`                                                    |
| `ANONYMOUS_NAME_SALT`, `PASSWORD_PEPPER`, `OTP_SECRET_KEY` | Independent high-entropy secret values                               |
| `MAILER_ADDRESS`                                           | A sender address, e.g. `noreply@marefair.org`                        |
| `SMTP_RELAY`, `SMTP_USERNAME`, `SMTP_PASSWORD`             | The approved SMTP relay and credentials                              |
| `S3_REGION`                                                | `auto` (required by the Cloudflare R2 S3 client)                     |
| `S3_SCHEME`                                                | `https`                                                              |
| `S3_HOST`                                                  | `<account-id>[.<jurisdiction>].r2.cloudflarestorage.com` (host only) |
| `S3_PORT`                                                  | `443`                                                                |
| `S3_BUCKET`                                                | A dedicated private Fairbooru R2 bucket; do not reuse Janny's bucket |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`               | R2 Object Read & Write token scoped only to the Fairbooru bucket     |
| `WEB_AWS_ACCESS_KEY_ID`, `WEB_AWS_SECRET_ACCESS_KEY`       | Separate R2 Object Read Only token scoped only to that bucket        |
| `GOOGLE_WORKSPACE_CLIENT_ID`                               | The OAuth web-client ID                                              |
| `GOOGLE_WORKSPACE_CLIENT_SECRET`                           | The OAuth web-client secret                                          |
| `GOOGLE_WORKSPACE_REDIRECT_URI`                            | `https://marefairdev.org/fairbooru/auth/google/callback`             |
| `GOOGLE_WORKSPACE_HOSTED_DOMAINS`                          | Comma-separated allowed Workspace domains, without `@`               |

`SMTP_PORT` is optional and defaults to `587`. `OPENSEARCH_JAVA_OPTS` is
optional and defaults to `-Xms1g -Xmx1g`. The web binding defaults to
`FAIRBOORU_WEB_BIND_IP=127.0.0.1` and `FAIRBOORU_WEB_PORT=8091`; keep it
loopback-only when the outer Caddy can reach the Unraid host network. The
optional `FAIRBOORU_CADDY_TRUSTED_IP` defaults to `172.29.246.1/32` and must
match the actual trusted outer-proxy peer seen by the inner Caddy.

`FAIRBOORU_JANNY_ORIGIN` and `FAIRBOORU_JANNY_TOKEN` are separate host-managed
settings for grant-protected archive actions. They are intentionally not needed
for Workspace sign-in or public reads. If they are absent or Janny is
unavailable, protected archive actions remain denied; do not replace them with
a local role, password, or API-key fallback.

`TUMBLR_API_KEY` is not required: the Tumblr scraper is retained for inherited
code, but it declines Tumblr URLs without a configured key. hCaptcha keys are
also not required by the mounted `ArchiveRouter`; its active controllers do not
use `CaptchaPlug` or `CheckCaptchaPlug`. Those legacy plugs remain unchanged
and continue to reject invalid challenges if a route using them is deliberately
restored.

Create a separate R2 bucket for Fairbooru in the Cloudflare account, with public
access and public custom domains disabled. Create two API tokens restricted to
that bucket: Object Read & Write for the app/worker, and Object Read Only for
the Caddy web container. Do not reuse Janny's bucket or credentials: its
checked-in service performs caller-keyed object listing/move/delete operations,
so a shared bucket is not a safe namespace boundary. Cloudflare documents the
default S3 endpoint as
`https://<ACCOUNT_ID>.r2.cloudflarestorage.com`; use `S3_HOST` for the hostname,
`S3_SCHEME=https`, `S3_PORT=443`, and `S3_REGION=auto`. If the bucket is in a
specific jurisdiction, use the matching endpoint documented by Cloudflare. The
AWS-compatible credential names do not require an AWS account. See
[R2 S3 API setup](https://developers.cloudflare.com/r2/get-started/s3/) and
[R2 API token scope](https://developers.cloudflare.com/r2/api/tokens/).

The Unraid Compose file uses this remote R2 endpoint; it has no local `files`
S3 proxy or file-data volume. The development `docker-compose.yml` remains on
its separate local S3proxy stack. Compose injects `.env` into the app and
worker. The web container gets only the explicit proxy, base-path, bucket, and
read-only S3 settings it needs; it does not receive the entire application
`.env`. The database, search, and queue services have no host-published ports;
R2 is reached only over outbound TLS from app/worker and the inner Caddy.

## `/fairbooru` proxy contract

The outer Caddy must terminate HTTPS, preserve the original host, and strip the
public path exactly once before proxying to the private web binding. Add this
route before any broader catch-all in the existing `marefairdev.org` site:

```caddyfile
@fairbooru_root path /fairbooru
redir @fairbooru_root /fairbooru/ 308
handle_path /fairbooru/* {
    reverse_proxy 127.0.0.1:8091
}
```

This upstream address assumes Caddy runs on the Unraid host or in host network
mode. If Caddy runs in an isolated bridge container, do not change the binding
to `0.0.0.0` as a workaround; establish and verify a private proxy-only route
before deployment. The exact network path depends on the host's Caddy topology,
which this repository change does not alter.

The versioned inner Caddy image uses
[`docker/unraid/Caddyfile`](../docker/unraid/Caddyfile). It removes any incoming
`X-Forwarded-Prefix` and sets the configured `/fairbooru` value when proxying to
Phoenix. The endpoint accepts that prefix only from the fixed web-container IP
`172.29.246.2`, only when the request path is already stripped, and before
forwarded-IP rewriting; missing, untrusted, duplicate, or still-prefixed
requests are rejected. The private R2 bucket has no public URL configured; the
inner Caddy only reads its explicit avatar/advert/badge/tag prefixes. Archive
`/img` requests continue through the application authorization path, and the
Caddy object-tree deny must remain in place. The externally visible route is
`https://marefairdev.org/fairbooru`; generated HTML, CSS/JS links, API/media
URLs, session cookies, and the Workspace callback include the prefix. The
inner Caddy keeps `/img` private and no-store and denies direct object-tree
paths. It never redirects archive media to R2 or exposes R2 credentials to
clients.

The Google OAuth client must be an Internal Workspace client with the exact
authorized redirect URI
`https://marefairdev.org/fairbooru/auth/google/callback`. The host `.env` must
use that URI and `APP_ORIGIN=https://marefairdev.org`; do not include
`/fairbooru` in `APP_ORIGIN`. A missing OAuth setting blocks sign-in rather than
enabling a legacy login.

## Manual first deployment and verification

1. Confirm the `fairbooru-dev` runner is online and idle, the appdata directory
   and `.env` exist on the runner host, and the `development` Environment is
   available. Check only that required values are present; never print the
   `.env`, resolved Compose configuration, or container environment.
2. From the GitHub Actions page, run **Fairbooru manual deployment** on
   `master` with target `development`. The build/deploy must use the exact
   dispatched commit. Verify the run SHA with:

   ```sh
   gh run view <run-id> --json headSha,status,conclusion
   ```

   `headSha` must equal the dispatched 40-character commit SHA, and the run
   must complete successfully.

3. On Unraid, inspect service state without dumping container environments:

   ```sh
   cd /mnt/user/appdata/fairbooru-dev
   docker compose --project-name fairbooru-dev -f compose.yml config --quiet
   docker compose --project-name fairbooru-dev -f compose.yml ps
   ```

   PostgreSQL, OpenSearch, and Valkey should be healthy; `mediaproc`, `app`,
   `worker`, and `web` should be running, with the web health check passing.
   The generated Compose file and release manifest live under appdata, not the
   temporary Actions checkout. R2 is external and has no Compose container.

4. From an authorized host outside the Unraid server, check the page, assets,
   and read-only search API. These commands print status codes only:

   ```sh
   base=https://marefairdev.org
   for path in \
     /fairbooru/sessions/new \
     /fairbooru/css/application.css \
     /fairbooru/js/archive.js \
     /fairbooru/api/v1/json/search/images
   do
     curl --fail --silent --show-error --output /dev/null \
       --write-out "$path %{http_code}\n" "$base$path"
   done
   ```

   Each request should return `200`. In a synthetic staging fixture only,
   follow a public image's generated `/fairbooru/img/...` URL and verify
   GET/HEAD and a single-range GET (`206`). Verify a private asset and a
   previously issued direct media URL cannot return bytes or range/size
   metadata to an unauthorized actor. A direct, unauthenticated request for the
   same synthetic object at the R2 S3 endpoint should return `403`:

   ```sh
   curl --silent --show-error --output /dev/null --write-out '%{http_code}\n' \
     'https://<account-id>.r2.cloudflarestorage.com/<bucket>/<synthetic-object-key>'
   ```

   Do not use real art for this check.

5. To verify the OAuth path, use the rendered Workspace sign-in form and check
   that Google's authorization request contains the exact callback URI above.
   Do not copy OAuth codes, state, tokens, cookies, or secrets into logs or
   tickets. This repository change does not execute a real sign-in; the OAuth
   client settings and HTTPS callback must be configured by the operator.
6. The deploy script runs
   `/usr/local/bin/setup-production --preflight` before stopping app services,
   then one serialized setup/migration while app, worker, web, and media
   processor are stopped. For an initialized database, the preflight should
   report `Ready to upgrade.`; a fresh database reports that there is no
   initialized schema to preflight. The setup run loads the base structure on a
   fresh database, applies SQL/release migrations, and migrates search indexes.
   Afterward, inspect search status:

   ```sh
   docker compose --project-name fairbooru-dev -f compose.yml exec -T app \
     philomena eval 'Philomena.Release.search_status()'
   ```

   It should show the desired search-index versions live with no required
   migration action.

The isolated fake-Docker test
[`test/deployment/unraid-deploy-test.sh`](../test/deployment/unraid-deploy-test.sh)
exercises the migration ordering and image-digest rollback branches without
starting services or touching host volumes. A first deployment has no previous
image digest: if setup or health verification fails, the script stops candidate
application services and preserves the volumes, but there is no image to
restore. On later upgrades, a failed migration or post-deploy health check
restores the previous image digests without deleting volumes. SQL and search
migrations are not automatically reversed; database changes must remain
compatible with the previous application image for image rollback to be useful.
Do not deliberately cause a live failure to test rollback.

The operator must separately install the outer Caddy route and complete the
existing media-origin/cache cutover in
[`archive-media-delivery.md`](archive-media-delivery.md). This change has not
modified live Caddy, deployed the workflow, created/inspected an R2 bucket or
credentials, made an R2 request, or tested real Google sign-in. A dedicated
private bucket and its two bucket-scoped tokens must be created and configured
locally before the development preflight passes. Never use
`docker compose down -v`; it deletes persistent data.
