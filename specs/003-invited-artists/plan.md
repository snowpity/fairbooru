# Implementation and compatibility

- [Janny Tools](https://github.com/snowpity/janny-tools) owns verified appointments, the volunteer roster, environment selection, grant changes, delivery status and audit history. Only development management is exposed. The shared SQL Server migration is additive.
- [Volunteers](../../lib/philomena/volunteers.ex) owns invitation and reset transactions, the local account link and worker delivery. [Users](../../lib/philomena/users.ex) persists ordinary users and hashed session tokens. Local passwords stay on Fairbooru.
- [UserAuth](../../lib/philomena_web/user_auth.ex) checks the local session, expiry, live generation and required TOTP. [Grants](../../lib/philomena/archive/grants.ex) consumes a single current decision for the request. [ArchiveRouter](../../lib/philomena_web/archive_router.ex) mounts only the new explicit flows. Existing API and feed readers clear website authority.
- [Storage](../../lib/philomena_media/objects.ex) propagates a complete object write failure so existing upload retries run. Published and private media both retain their authorized same-origin routes. Development stays on disk 3.
- [Deployment](../../docs/unraid-deployment.md) stages a compatible release before activating access. The relay uses verified STARTTLS without a password. The [contract](contracts/janny.md) covers the only new remote operations.

The upstream community router remains unmounted. SQL access stays inside each application, and the public API does not change. Verify partial and denied actions alongside successful operations using synthetic accounts. Keep real identifiers, credentials, links and artwork out of fixtures and handoffs.
