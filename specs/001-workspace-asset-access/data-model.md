# Data and transitions

- **Workspace member (`User.google_subject`):** An immutable Google subject, under the canonical Google issuer, binds to at most one existing or new `users.id`. Unbound legacy records retain all foreign keys and do not authenticate. Verified managed account status is periodically renewed. Existing local account restrictions and TOTP remain independent.
- **Grant decision:** One fresh set of five possible independent grants per protected request; never persist it. The action and the target's pre-change SQL visibility must both be authorized from that set. Unknown identity and invalid/unavailable responses cannot elevate anyone.
- **Asset (`Image.visibility`):** SQL visibility is non-null and constrained to `private | public`, separate from `hidden_from_users`, approval, user hides and filters. New and unverified legacy rows start private. Only the publication operation changes visibility. Keyed APIs never read private rows.
- **Tags and bytes:** Ordinary tag relations remain ordinary tags. A visibility label is derived when displaying/querying a record, not from taggings. A soft-deleted record and its stored bytes must not be readable. A reversible restore does not imply publication.
- **Search:** A search document, cached count, old URL, gallery thumbnail, alias or feature relation is not proof of current membership in a public result set.

### Write and migration details

The website's granted upload inserts an approved **private** row after ordinary intake checks. It does not approve any existing row. Create, ordinary tag edit, publish, unpublish, delete and restore return ID-only receipts; clients must make a separate scoped read for metadata or media. Deletion sets `archive_deleted_at` and `hidden_from_users` without moving objects. Restore only clears an archive tombstone, not an inherited moderation hold. Neither operation changes the stored publication state.

The locked target must be public, or private with `view_private`, in addition to the action grant. Restore checks the tombstone's retained visibility. A successful public-to-private unpublish does not check the new private state as a _precondition_, nor does it grant continued read access. Existing hides and pre/post filters remain separate from this visibility check.

Migration `20261209000002` treats every existing image as private, even if it has a legacy `[public]` tag or alias. It renames colliding tag rows to unique `archive legacy label …` names without changing their IDs, taggings or history. SQL rejects subsequent reserved-name inserts and renames, including bulk imports. Rebuild derived tag/search indexes after migration if retaining them. Downgrade drops the publication state, does not recreate legacy names, and leaves deleted rows hidden; never expose inherited readers or direct object routes during rollback.
