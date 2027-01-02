# Azure hosting acceptance

- [x] S1. Define the VM and scoped identities under `infra/`, secret transfer
      and configuration contracts under `scripts/azure/`.
- [x] S1, S3. Replace automatic home-host deployments with a gated
      [GitHub workflow](../../.github/workflows/deploy.yml) and host reconciler.
- [x] S2, S3. Implement isolated Compose networks, Caddy maintenance routing,
      storage probes and Janny sign-in guards in `docker/azure/`, `config/runtime.exs`
      and `lib/philomena*/`.
- [x] S4. Implement encrypted backups, recovery instructions, spending alerts
      and the monthly egress meter. Add [offline tests](quickstart.md).
- [x] S1. Separate Contributor provisioning from administrator role assignments.
      Check both templates and their boundaries in CI.
- [ ] S1. Verify group access, confirm funding, pricing and
      regional capacity. Validate the live deployment preview before creating resources.
- [ ] S1. Apply and verify the scoped data roles, then revoke the five temporary
      operator assignments and remove the vault firewall exception after import.
- [ ] S1, S2. Import secrets, verify inventory and freeze old writers, test the
      tunnel, deployment, restore and rollback. Verify the archive in a browser.
- [ ] S4. Test simultaneous load and egress enforcement on the actual VM.
      Switch DNS only after staging passes. Verify TLS for both names.
- [x] S3. Implement operator enrollment, automatic development selection and
      manual production verification. Exercise denied dispatches and host
      upgrades in `test/deployment/azure_release_test.py`.
- [ ] S3. Verify bucket and integrations, enroll the operator and confirm a
      manual production release promotes the active development image IDs.
- [ ] S4. After seven days and rollback acceptance, retire obsolete application
      services and legacy vault permissions. Preserve disk 3 and other sites.
