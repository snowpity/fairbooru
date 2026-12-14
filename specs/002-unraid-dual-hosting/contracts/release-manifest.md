# Release manifest contract

The workflow artifact `fairbooru-release-<full-sha>` contains one `release.env`
file with exactly these non-secret keys:

```text
FAIRBOORU_APP_IMAGE=ghcr.io/snowpity/fairbooru-app@sha256:<64 lowercase hex>
FAIRBOORU_WEB_IMAGE=ghcr.io/snowpity/fairbooru-web@sha256:<64 lowercase hex>
FAIRBOORU_MEDIAPROC_IMAGE=ghcr.io/snowpity/fairbooru-mediaproc@sha256:<64 lowercase hex>
FAIRBOORU_RELEASE_REVISION=<full 40-character lowercase commit SHA>
FAIRBOORU_BASE_PATH=
FAIRBOORU_OBJECT_PREFIX=<fairbooru-dev or fairbooru-prod>
```

The workflow selects `fairbooru-dev` for development and `fairbooru-prod` for
production. The prefix must match the target's Compose project exactly, with
no trailing slash. A missing, duplicate or mismatched prefix or a manual
`FAIRBOORU_OBJECT_PREFIX` in the host `.env` fails preflight.

The controller records the same six fields in `active-release.env` on success.
For [disk 3 development](../../../docs/unraid-deployment.md#development-storage-on-disk-3)
it also records `FAIRBOORU_DISK3_RELEASE=true` and `FAIRBOORU_ART_RELEASE`
as `true` or `false`. Preflight rejects either marker in the workflow artifact
or host `.env`. Activate Art only after a compatible disk 3 release has recorded
the Art marker. Rollback enables Art and the Workspace relay only when both
the previous marker and the current host opt-ins allow it.
Status and rollback commands for a
marked release require both `-f compose-<sha>.yml` and
`-f compose-<sha>.yml.storage.yml` in that order.

When upgrading from an active release without a prefix, keep development in
sign-in-only mode until the new release is active. See the
[storage upgrade procedure](../../../docs/unraid-deployment.md#shared-private-r2-bucket).

The deployment controller rejects missing/duplicate keys, tag-only image
references, wrong package names, malformed digests, a non-full revision, or a
revision that differs from the workflow event. This file must never contain a
credential or secret.
