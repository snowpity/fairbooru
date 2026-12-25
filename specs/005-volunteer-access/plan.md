# Production volunteer rollout

## What changes for the Art team

The production Janny Tools portal opens the production roster directly. A development portal opens only the development roster. Art shows the site and offers no environment selector. The server rejects cross-site reads and changes. If its own roster is disabled, the portal shows that it is unavailable. The shared service still authenticates each Fairbooru worker separately.

## Release order

1. Release Janny first with production management off. The [v2 contract](../003-invited-artists/contracts/janny.md) keeps the old empty claim request valid during the transition.
2. Release Fairbooru with the stricter Google checks. Confirm both sites reject a non-lead. Remove and restore a synthetic appointment and check the old session stays invalid.
3. Verify the Workspace relay sender and Azure outbound address, then enable mail and volunteer access together in development using the [Azure runbook](../../docs/azure-deployment.md). Test a controlled invitation, resend, password recovery, role removal and bulk disable.
4. After that rehearsal, enable production mail and volunteer access together on Fairbooru. In Janny set `Fairbooru__ProductionRosterEnabled=true` only with separate service credentials. Confirm with a controlled production invitation and synthetic file. Set that flag to `false` and return Fairbooru to lead-only settings to suspend volunteer access. Revoke pending invitations and grants before reactivation if they must stay invalid.

## Constitution check

WorkspaceController checks the current appointment before local registration. UserAuth rechecks the generation for website and media requests. The public archive API removes website authority. Users owns second-factor consumption. Janny owns the invitation deadline, environment and grant history. Volunteers persists the deadline in the existing PostgreSQL field, sends mail after commit and queues reset IDs through Exq. A retry must respect superseded IDs. Storage bytes, indexes and the database schema are unchanged. Test with isolated fixtures. Live relay delivery, production sign-in and private storage checks remain separate.
