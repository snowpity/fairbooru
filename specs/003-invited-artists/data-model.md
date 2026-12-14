# Account and invitation state

A Workspace user has a unique Google subject. A volunteer is a confirmed ordinary user with no Google subject and one matching volunteer account. A legacy user with neither binding has no website login in Art mode.

PostgreSQL stores a UUID primary key, unique email, generation, optional unique user ID, expiring invitation and reset digests, and a pending recovery job ID in `volunteer_accounts`. A fresh invitation consumes the previous generation locally and clears outstanding credentials. The remote generation check blocks stale use even before the worker runs. Acceptance locks the account, creates or updates its own user, consumes the digest and reports acceptance. An unconfirmed service result rolls the transaction back. The service accepts repeat acknowledgements for the same accepted generation.

Dedicated session tokens in `user_tokens` use separate Workspace and volunteer contexts. A password reset invalidates all sessions under the same transaction. Issuance checks the locked password hash to prevent concurrent resets from leaving an old login alive.

Janny SQL Server retains verified subjects and durable appointments with a new ID on each appointment. Volunteers are unique per environment and email. Permission edits advance a concurrency revision. Disable and reinvite advance the credential generation. Delivery attempts and decisions remain in the event log. Old unscoped assignments confer no authority.
