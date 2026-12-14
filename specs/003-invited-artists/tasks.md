# Art rollout checklist

- [x] Lead access and revocation through [WorkspaceController](../../lib/philomena_web/controllers/workspace_controller.ex) and its [request tests](../../test/philomena_web/controllers/workspace_controller_test.exs).
- [x] Invitation and recovery lifecycle through [Volunteers](../../lib/philomena/volunteers.ex) and its [tests](../../test/philomena/volunteers_test.exs).
- [x] Request-specific grants, denial during outage and browser session isolation in [volunteer request tests](../../test/philomena_web/controllers/volunteer_controller_test.exs).
- [x] Relay and rollout guards in [deployment tests](../../test/deployment/unraid-deploy-test.sh). Verify total write failure in [object tests](../../test/philomena_media/object_key_test.exs).
- [x] Confirm a pre-change SQL restore point, apply the Janny migration, deploy the shared service and appoint the first verified lead. See [Janny Tools #52](https://github.com/snowpity/janny-tools/pull/52).
- [x] Cover lead-only staging with [session tests](../../test/philomena_web/controllers/workspace_controller_test.exs) and [grant checks](../../test/philomena/archive/art_lead_grants_test.exs).
- [ ] Confirm relay authorization and controlled inbox delivery. Complete [live acceptance](quickstart.md) before admitting real artwork.
