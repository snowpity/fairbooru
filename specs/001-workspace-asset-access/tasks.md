# Tasks: Workspace asset access

- [x] T001 Specify the canonical provider request, responses and failure behavior in `contracts/grants.md`.
- [x] T002 [P] [US1] Bind `User.google_subject` as described in `data-model.md` in `lib/philomena/users/user.ex` and `priv/repo/migrations/`; validate OIDC and bounded sessions in `lib/philomena_web/user_auth.ex`.
- [ ] T003 [US1] Verify valid, unrostered, stale, unmanaged and account-collision paths with synthetic cases under `test/philomena_web/`.
- [x] T004 [P] [US2] Implement and exercise the five independent grants from `contracts/grants.md` in `lib/philomena/archive/grants.ex`, with no cached allow decision.
- [x] T005 [US2] Constrain `Image.visibility` per `data-model.md`; enforce grants, reserved names and independent reversible transitions in `lib/philomena/images.ex`, `lib/philomena/tags.ex` and `priv/repo/structure.sql`.
- [x] T006 [US3] Filter authoritative SQL results, counts, galleries, featured, random, feeds, embeds and API reads in `lib/philomena/archive.ex` and expose only scoped operations in `lib/philomena_web/archive_router.ex`.
- [x] T007 [US3] Enforce fresh authorization on all file representations in `lib/philomena_web/controllers/archive_media_controller.ex` and both Caddyfiles under `docker/`; cover headers, ranges and revocation.
- [ ] T008 Document cutover/rollback and exercise the isolated matrix in `quickstart.md`; distinguish checked behavior from deployment prerequisites.
- [x] T009 [US2] In `lib/philomena/images/archive_mutation.ex`, authorize the action and current target visibility from one fresh grant set. Cover all existing-target operations, including restore and the submitter's own private asset.
- [x] T010 [US3] Restore independently scoped public information routes in `lib/philomena_web/archive_router.ex`; reuse inherited presentation without the global asset-bearing layout. Record concrete blockers for other route groups.

Identity and the wire client can be developed independently of storage and media. Publication and identity must be present before integrated private reads/writes; delivery depends on the same scoped reader as metadata. Do not cut over until T008 is verified.

T003 and T008 remain open for the integrated run. The [acceptance matrix and evidence](quickstart.md) distinguishes standalone checks from that release gate.
