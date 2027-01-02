# Azure hosting for Fairbooru

## Decisions

Move the application to Snowpity's subscription. Use one continuously available
Ubuntu VM in East US, a static IPv4 address and two 64 GiB Standard SSDs.
Share the host administration boundary. Separate the data and permissions for
each environment. Funding, subscription rights and the production storage
provider are external dependencies. Keep the running host through validation.
A fresh development database and empty queues are intentional.

## Acceptance scenarios

1. **P1 – Stage development.** Given approved funding and quota, a group
   Contributor can create resources without permission to assign roles. The
   VM, publishers and operator receive no data access from this step. A group
   administrator can assign the scoped roles without redeploying the host.
   The operator can then copy Fairbooru secrets without modifying Janny
   and connect the private disk 3 store. A successful trusted master build
   starts a working development archive. Wrong host, bucket, proxy, secret,
   failed signed range read or failed grant lookup prevents activation.
2. **P1 – Protect the archive.** Given a designated Workspace lead, Google
   sign-in provides the existing Janny controls. Verify an upload, thumbnail,
   tag edit and reversible publication. Anonymous requests for private media
   are denied. Revocation takes effect on the next request. Dropping the
   tunnel closes new development requests without switching storage.
3. **P1 – Control production.** An unrelated branch, failed build, missing
   bucket, missing approval, or stale development release cannot promote.
   On an enrolled VM, approval is a fresh manual production dispatch by the
   configured GitHub account. The operator can select the current verified
   development release without copying a run ID or signing into Azure.
   Automatic workflows, other callers and reruns cannot promote.
   With all gates satisfied, only the tested image IDs are promoted. The apex
   serves maintenance until explicitly switched. Production has its own
   credentials, data services and object prefix, with no tunnel route.
4. **P1 – Recover and control costs.** Routine publishers cannot run host
   commands or read vaults. Backups are encrypted before upload and recoverable
   in an isolated database. Failure before migration preserves the existing
   service. An interrupted migration requires recovery review. At 40 GiB of
   measured monthly outbound traffic warn, at 50 GiB return maintenance on both
   sites, and clear the traffic restriction on UTC month rollover. Target $85
   monthly. No automatic paid upgrades.

Public API, archive visibility defaults, Janny staffing rules and production
launch authorization are unchanged. Application-level upload durability during
a prolonged network outage remains an independent concern.
