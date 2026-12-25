# Seasonal archive access

An Art appointment in Janny Tools authorizes a verified Google identity across both archives. Previously development also signed in other Workspace members with public access. The deployed sites must now reject that login before creating a local user. An expired, replaced or missing appointment must invalidate the current session on the next request, even if Google still accepts the member. Published work stays public.

1. An administrator verifies and appoints a lead. A season ends when the administrator removes the appointment. A new appointment requires a fresh sign-in. Ordinary Janny staff roles and Google department membership are outside this decision.
2. A verified administrator or lead manages only the roster for that Janny deployment. An invitation creates a local volunteer, never a lead. Development and production have independent identities, grants, deadlines and audit events. Only a verified administrator can delegate publishing or deletion. Removing an appointment does not cancel separately issued volunteer grants. Review and disable these at season end.
3. A volunteer receives a single-use link showing the deadline set at issue. Delayed delivery cannot extend that deadline. Requesting recovery gives the same browser result during a queue outage. A failed submission is retried without including a mailbox or secret in logs.
4. A second-factor challenge can consume a valid time step or backup code once. A personalized API credential must not revive a locked account or confer private media access.

Public image responses and embeds withhold internal account identifiers, submission filenames, source links and hashes. Public text descriptions and artist tags remain visible. Keep those internal fields out of public search predicates and preserve stored hiding filters. These changes do not introduce departmental sign-in, grant Art based on email, or change who may read published art.
