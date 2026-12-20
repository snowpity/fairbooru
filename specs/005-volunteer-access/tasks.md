# Verification checklist

- [x] Verify paired Google login, revocation and reappointment through the mounted Workspace controller and both Azure runtime fixtures.
- [x] Verify the Janny v2 claim deadline, invalid responses and reset queue failures in the Volunteers tests.
- [x] Verify single-use challenges, body-only submission, locked credentials and public-only API results. Check old media URLs after revocation.
- [x] Verify Janny roster isolation, authorization, stale selections and session loss in its backend, Angular and packaged browser suites. See [Janny Tools #54](https://github.com/snowpity/janny-tools/pull/54).
- [ ] Rehearse the controlled mailbox and media checks in the [rollout plan](plan.md) before production invitations.
