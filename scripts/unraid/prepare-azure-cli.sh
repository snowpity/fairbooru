#!/usr/bin/env bash
set -euo pipefail

if command -v az >/dev/null 2>&1; then
  exit 0
fi

fail() {
  printf 'Fairbooru Azure CLI preparation failed: %s\n' "$1" >&2
  exit 1
}

[[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_REPOSITORY:-} == snowpity/fairbooru &&
   ${GITHUB_REF:-} == refs/heads/master && ${FAIRBOORU_TARGET:-} == development &&
   ${RUNNER_OS:-} == Linux &&
   ( ${GITHUB_EVENT_NAME:-} == push || ${GITHUB_EVENT_NAME:-} == workflow_dispatch ) ]] ||
  fail 'only the trusted development deployment on master may install the CLI.'
[[ ${RUNNER_TEMP:-} == /* && -d $RUNNER_TEMP && $RUNNER_TEMP != *[$'\r\n:']* &&
   -f ${GITHUB_PATH:-} && -w $GITHUB_PATH ]] || fail 'runner paths are unavailable.'

# Keep the CLI available through the azure/login post-job cleanup. The runner
# clears RUNNER_TEMP between jobs. Never pass OIDC or workflow tokens to pip.
umask 077
root=$(mktemp -d "$RUNNER_TEMP/fairbooru-az.XXXXXXXX")
isolated() {
  env -i PATH="$PATH" HOME="$root" TMPDIR="$root" PIP_CONFIG_FILE=/dev/null \
    AZURE_CORE_COLLECT_TELEMETRY=false AZURE_CONFIG_DIR="$root/config" "$@"
}

isolated python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 10))' ||
  fail 'install Python 3.10+ with venv or provide az on the runner.'
isolated python3 -I -m venv "$root/venv" ||
  fail 'Python venv with pip is required when az is unavailable.'

# Microsoft wheel and SHA-256 from https://pypi.org/pypi/azure-cli/2.94.1/json
version=2.94.1
wheel="https://files.pythonhosted.org/packages/88/2e/92e37ea1a4bcd78fcb04e7ded773f39027c58e8395350b46051406029f12/azure_cli-$version-py3-none-any.whl"
sha256=51d79175ffeef3dbb4abe4aba16d0cd951dd128a892aa4a2331179119b679b98
isolated "$root/venv/bin/python" -I -m pip --isolated --disable-pip-version-check \
  --no-input --no-cache-dir install --quiet --only-binary=:all: \
  --index-url https://pypi.org/simple "$wheel#sha256=$sha256"

# Publish only az. Preserve the job's AZURE_CONFIG_DIR and forward arguments
# unchanged for both azure/login and the Key Vault download step.
mkdir "$root/bin"
cat > "$root/bin/az" <<'AZ'
#!/bin/sh
exec "${0%/*}/../venv/bin/python" -I -B -m azure.cli "$@"
AZ
chmod 700 "$root/bin/az"
installed=$(isolated "$root/bin/az" version --query '"azure-cli"' --output tsv --only-show-errors)
[[ $installed == "$version" ]] || fail 'unexpected CLI version.'
printf '%s\n' "$root/bin" >> "$GITHUB_PATH"
