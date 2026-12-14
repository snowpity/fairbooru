# Release manifest contract

The workflow artifact `fairbooru-release-<full-sha>` contains one `release.env`
file with exactly these non-secret keys:

```text
FAIRBOORU_APP_IMAGE=ghcr.io/snowpity/fairbooru-app@sha256:<64 lowercase hex>
FAIRBOORU_WEB_IMAGE=ghcr.io/snowpity/fairbooru-web@sha256:<64 lowercase hex>
FAIRBOORU_MEDIAPROC_IMAGE=ghcr.io/snowpity/fairbooru-mediaproc@sha256:<64 lowercase hex>
FAIRBOORU_RELEASE_REVISION=<full 40-character lowercase commit SHA>
FAIRBOORU_BASE_PATH=
```

The deployment controller rejects missing/duplicate keys, tag-only image
references, wrong package names, malformed digests, a non-full revision, or a
revision that differs from the workflow event. This file must never contain a
credential or secret.
