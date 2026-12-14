# Art leads and invited volunteers

## Scope

The existing archive already separates public browsing, private viewing and five independent capabilities. This change replaces open Workspace membership when the development Art rollout is enabled. It leaves the public JSON API, publication rules and object keys unchanged.

## User stories

1. A verified Janny administrator appoints an Art lead. Only the Google account verified for that appointment can use staff login. It receives all five capabilities. Removing and reassigning Art cannot revive the earlier session.
2. A lead invites a personal or organizational email and selects upload, private viewing and tagging individually. The volunteer needs no Janny account. Accepting a live invitation sets credentials on Fairbooru, and uploading alone returns a receipt. Only administrators grant publishing or reversible deletion.
3. A volunteer recovers a password with a single-use link. A changed password revokes earlier sessions. Neither flow can take over an existing local or Google account, change supplied permissions or bypass a required second factor.
4. A manager cancels pending invitations or deactivates a selection. The next protected request fails, including a direct media request. Changes preserve attribution and history. A new invitation is required for returning volunteers.
5. When Janny is unreachable, public images remain available. Anonymous browsing and public API reads never require a service decision. A credential for one environment cannot select another roster.

Production remains disabled during this rollout. Development mail is marked as such. The live acceptance steps are in [quickstart.md](quickstart.md).
