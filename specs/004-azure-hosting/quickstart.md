# Verify Azure hosting

From the repository root with Azure CLI, Python 3.11+, Node and Docker, run the
following on Linux. The template check does not deploy resources.

```
az bicep build --file infra/main.bicep --stdout | python3 -B infra/check.py
az bicep build --file infra/access.bicep --stdout | python3 -B infra/check.py --access
python3 -B -m unittest discover -s test/deployment -p 'azure_*_test.py'
python3 -B test/deployment/azure-network-test.py
node test/deployment/azure-runtime-test.mjs
docker compose build app
docker compose run --rm --no-deps -T -e MIX_ENV=test app elixir test/deployment/azure-runtime.exs
```

Use [the repository checks](../../AGENTS.md) for application tests, security,
linting and builds. Exercise the development provider with
`bash test/deployment/development-storage-test.sh` in the disposable test stack.

The [operator runbook](../../docs/azure-deployment.md) covers staging, DNS and
rollback. Capture release IDs, public status codes, restore checksums and
redacted test results. Never record tokens or private media in a release log.
Only a live staging drill can establish quota, identity bindings, storage
reachability, end-user permissions, sustained capacity and recovery.
