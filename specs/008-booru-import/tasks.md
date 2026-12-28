# Implementation and checks

- [x] P1. Implement the provider and transport. Exercise URL parsing, visibility, response limits, cache and backoff in `test/philomena_proxy/booru_test.exs`.
- [x] P1. Add the form and shared private submission pipeline. Check the mounted volunteer flow, revocation, tag restrictions, confirmation, stale reviews and duplicates in `test/philomena_web/controllers/booru_import_controller_test.exs`. Exercise preview updates and pending submissions in `assets/js/__tests__/archive.spec.ts`.
- [x] P2. Migrate the database and update the structure dump. Check the attribution contract in `test/philomena/images/import_credit_test.exs` and `test/philomena_web/controllers/import_credit_controller_test.exs`.
- [x] P2. Refresh [artist, artwork and developer guides](../../docs/guides/README.md) and corresponding Janny Tools Help from synthetic fixtures.

For a release, import a single authorized public post in development. Check the reviewed metadata, private access and an anonymous API denial. Leave production free of test submissions.
