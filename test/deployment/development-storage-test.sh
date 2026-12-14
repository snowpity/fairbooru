#!/usr/bin/env bash
set -Eeuo pipefail

# Run after the Compose test suite, using synthetic credentials and a disposable
# filesystem. Neither the existing files service nor any host bucket is used.
export S3PROXY_IDENTITY=aaaaaaaaaaaaaaaaaaaa
export S3PROXY_CREDENTIAL=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
store=$(docker run -d --rm --network philomena_default --network-alias store --tmpfs /data \
  -e S3PROXY_ENDPOINT=http://0.0.0.0:8080 -e S3PROXY_AUTHORIZATION=aws-v4 \
  -e S3PROXY_IGNORE_UNKNOWN_HEADERS=true -e S3PROXY_IDENTITY -e S3PROXY_CREDENTIAL \
  -e JCLOUDS_PROVIDER=filesystem -e JCLOUDS_FILESYSTEM_BASEDIR=/data \
  andrewgaul/s3proxy:4.2.0@sha256:2ea6a1178aecdfdda5caa2b37e10fc73c9359f066b4a0a3f8ff1efbac9634159)
trap 'docker stop "$store" >/dev/null' EXIT

# shellcheck disable=SC2016
docker compose run --rm --no-deps -T -e MIX_ENV=test \
  -e APP_ORIGIN=https://dev.fairbooru.org -e FAIRBOORU_OBJECT_PREFIX=fairbooru-dev \
  -e FAIRBOORU_LOCAL_STORAGE=true -e S3_HOST=store -e S3_PORT=8080 -e S3_BUCKET=fairbooru \
  -e S3_REGION=us-east-1 -e S3PROXY_IDENTITY -e S3PROXY_CREDENTIAL app sh -ec '
    mkdir /run/fairbooru-storage
    printf %s "$S3PROXY_IDENTITY" >/run/fairbooru-storage/identity
    printf %s "$S3PROXY_CREDENTIAL" >/run/fairbooru-storage/credential
    curl --retry 20 --retry-connrefused --retry-delay 1 -fs -o /dev/null http://store:8080/healthz
    curl --aws-sigv4 aws:amz:us-east-1:s3 -u "$S3PROXY_IDENTITY:$S3PROXY_CREDENTIAL" \
      -fsS -X PUT http://store:8080/fairbooru
    # Compose discards the previous test container and its local Hex archive.
    mix local.hex --force
    mix run --no-start --no-compile test/deployment/development_storage.exs
  '
