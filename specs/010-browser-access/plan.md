# Browser access implementation

[ArchiveAccessPage](../../lib/philomena_web/archive_access_page.ex) renders guidance in the existing archive layout for HTML requests. Route account navigation through [ArchiveRouter](../../lib/philomena_web/archive_router.ex) and show the visitor’s own account after the existing session and second-factor checks. Keep the Workspace binding available to JSON clients.

[ArchivePaths](../../lib/philomena_web/archive_paths.ex) maps short destination keys and numeric image IDs to known local screens. Both login forms pass a validated key. Carry it through the current Google flow or volunteer sign-in and consume it after any required second factor. Ignore unknown destinations. Recheck all grants at the destination.

## Constitution check

- **I–III.** Respect existing browser, API and media boundaries. Keep permission failures and hidden image responses private. Display no key, subject, private metadata or callback details in recovery pages.
- **IV.** No schema, storage, indexing, queue or configuration change. Rollback restores the previous navigation and ignores pending destination keys.
- **V.** Exercise the [acceptance cases](spec.md) with test identities and synthetic images. Check the developer handout against rendered fixtures. No live credentials or private art in the guide.
