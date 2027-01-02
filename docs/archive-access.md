# Fairbooru archive access

**Google sign-in requires an Admin, Art, direct staff or developer grant from Janny Tools.** Removing an assignment ends sessions based on that assignment on the next request. Reappointment requires signing in again. During an outage the archive still serves public content. A Workspace account or department name alone cannot establish a Fairbooru session.

**Admins** can view private images, upload or import, edit tags, publish or unpublish, and delete or restore images on both sites. Sign in to Janny Tools with your organization Google account first. If you already had a Fairbooru session, sign out and sign back in with the same Google account. Open a ready private image and select **Make public → Confirm publication**. Developer API keys require a separate grant.

## Opening a shared link

If a link asks you to sign in, use the account that was granted access. Fairbooru can return you to the image, submission form, Actions, account or API key page after sign-in. If a form timed out, review and submit it again. Signing in never repeats the previous action.

Open **Account → My account** to check your sign-in address. The links `/account` and `/profile` always show the current visitor’s own account. For developer access, use your approved Google Workspace account and ask a Janny Tools administrator if you need a grant. For artwork permissions, ask your Art lead.

Private, hidden and missing images share the same **Page unavailable** response for visitors who cannot view them. Browser visits to `/account/binding` go to **My account**. Clients requesting JSON still receive the existing Workspace binding response. API, feed and media requests keep their existing formats.

## Read artwork for website builds

1. Have an administrator check that your primary Google address (`snowpity.org` or `marefair.org`) is in **Admin Tools → Staff roster**. Sign in to Janny Tools with that account. A verified administrator can then reopen **Art → Manage developers**, search for you and select **Grant access** for the displayed site. Search covers verified roster entries only. An alias cannot bind a different roster entry.
2. Sign in to Fairbooru with the same Google account. Developers can browse all eligible artwork, including new private uploads as they become available. Search for `private` to see unpublished work or `public` to see only published work.
3. Open **Developer portal** at `/account/developer` or from **Account → My account**. Use **Quick start** to prepare requests and **Build scripts** for complete examples. Public builds use no key. For a protected preview, generate a key and immediately save it as `FAIRBOORU_API_KEY` in your build secrets. Fairbooru shows it once. Replacing it disables the old key.
4. Send one `Authorization: Bearer <key>` header over HTTPS on each [developer API](../openapi.yaml) request. Never put the key in URLs, client scripts, logs or published files. Protect the preview too. A public build can expose artwork even while the original stays private.

| Request                                   | Result                                                                                                                                    |
| ----------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `GET /api/developer/images`               | Images and total count, newest ID first. Optional `q`, `page` and `per_page` (1–100, default 25). For unpublished works use `?q=private`. |
| `GET /api/developer/images/{id}`          | One image with tags, dimensions, visibility, MIME type and a relative download path.                                                      |
| `GET /api/developer/images/{id}/download` | The full file for that image ID. Use the same bearer header for downloads, range and HEAD requests.                                       |

**Revoke access** in Janny Tools removes the developer's browsing and key access at the next request. **Revoke key** in Fairbooru disables just that key. Independent Art permissions stay in effect. Regranting developer access never restores an old key. Files already downloaded cannot be recalled.

### Follow replacement artwork in a website build

1. Find your batch with `GET /api/developer/images?q=site-2027`, using your shared tag in place of `site-2027`. For versioned work, each result has an `asset` with a stable `name`, numeric `id` and selected `version`. A top-level image `id` always refers to one specific image.
2. Use `GET /api/developer/assets/welcome-banner` for the latest processed version in a protected preview. The numeric asset ID works in place of the name. Use `GET /api/v1/assets/welcome-banner` without a key for a public website. It follows the published version, even while the team works on a private replacement.
3. Fetch the relative URL in `image.asset.download` from the same Fairbooru site. It pins the file to the version you just read, keeping the artwork and credit together. To pin a whole build to version 2, request `/api/v1/assets/welcome-banner?v=2` or download directly from `/api/v1/assets/welcome-banner/download?v=2`. The same suffixes work on the developer API.

Search and gallery counts include only the current version for that view. Older published versions remain available by their own image links and version pins. A pin still checks visibility, filters and access on every request. A missing or inaccessible version returns 404.

Volunteer endpoints return 404 while mail is off. Follow the [production rollout plan](../specs/005-volunteer-access/plan.md) to admit invited volunteers separately after relay approval. Neither stage falls back to legacy v1 grants.

## Manage the Art team

**For an active Workspace member**, open **Art → Workspace staff → Choose staff** in Janny Tools. Select the member by name or primary Google address. Check the displayed site, select the permissions and confirm **Grant access**. They can immediately choose **Sign in with Google Workspace** on Fairbooru. No Janny login, email confirmation or password is required for this path. A courtesy email lists the direct permissions. Someone already signed in as a developer should sign out and back in.

**For a failed or pending staff invitation**, choose **Use Google instead** and review the preselected permissions. Saving invalidates the old link. Only an Admin can carry over publishing or deletion. Existing password accounts are never linked to a Google identity by email.

1. A prospective lead signs in to Janny with their organization Google account. With Google teams enabled, verify Art and Leaders membership and confirm the department for multi-team leads. With manual appointments, a verified administrator assigns **Art** to the verified staff member in Admin Tools. Assignment is global. Admins already have full artwork access independently of Art appointments.
2. Art leads sign into Fairbooru through Google and receive all five capabilities. When Janny team access and Fairbooru Art access are enabled, verified Art staff inherit `view_private`, `create_asset` and `edit_tags`. Direct grants can add permissions for one site. Removing direct permissions leaves role-based access intact. The leads-only rollout still requires all five actions. External volunteers need an invitation. Developer access is read-only. Public registration stays closed.
3. Open **Art** in Janny Tools. The production portal manages only `fairbooru.org`. Use a development instance of Janny Tools for `dev.fairbooru.org`. Check the displayed site, then choose **Invite volunteer**. Private viewing covers the entire eligible archive. Only administrators can grant publishing and deletion. An invitation never appoints a manager. Delivery status means the relay accepted the message. Confirm receipt separately.
4. The volunteer opens the invitation within 72 hours, chooses a display name and password and signs in directly with Fairbooru. Recovery links expire after 30 minutes. Each link works once. If a link is incomplete, reopen the original email with JavaScript enabled. For a failed or expired invitation, confirm the address, correct delivery problems and select **Resend**.
5. For seasonal offboarding, select the volunteers and confirm deactivation. An administrator handles accounts with elevated grants. Pending links and existing sessions lose access at the next check. Reinstatement requires a new invitation and a new selection of grants. For staff, check Admin, Art and developer assignments separately. Removing one leaves independent grants in effect. Artwork attribution is preserved.

## Find and share artwork

Anyone can browse eligible published assets. With private viewing permission, search for `private` alone or combine it with ordinary tags, such as `private, moon, poster`. The website rechecks the current assignment on each signed-in request. During a Janny outage it serves public results without granting access to private assets or changes. The public API at `/api/v1` remains public-only.

The **Tags** directory lists all tags in the current view on one page, starting with original characters and artists. Select a tag to see its pictures. The website shows up to 100 pictures per page by default. Below the grid, choose **25**, **50**, **75** or **100** per page. Selecting a size returns to page one. For more than seven pages, enter a page number and select **Go**.

An image’s **Tags** panel links each tag to a matching search. Numbers reflect the images visible in that search. On public artwork, counts include only published work. On private artwork, ordinary tags count published and permitted private work together. The visibility chip counts only images with that visibility.

People with tag editing access can select **Edit** next to **Tags**, revise the comma-separated list and select **Save tags**. Keep the rating and at least three tags. The `private` and `public` labels reflect the image's visibility. Editing tags cannot change who sees the image. Old links using `[private]` and `[public]` still work. JSON image responses retain bracketed labels in `tags` and plain values in `visibility`.

### Change who can see an image

- **Publish an existing image.** Open the image and choose **Make public** beside **Private**. Review what will be shared, then choose **Confirm publication**. Opening the prompt alone leaves the image private.
- **Take an image off public pages.** Choose **Make private** beside **Public**. The change takes effect immediately. If you cannot view private artwork, you get a receipt instead of the image.
- **Submit a new image.** File uploads and reviewed imports start on **Private**. Choose **Submit privately** for team review. If you have publishing permission, you can instead choose **Public**, check the publication confirmation and select **Publish artwork**. Wait until Fairbooru accepts the submission. You can then close the tab while it finishes processing the file and thumbnails.

Publishing makes the artwork, description, tags and reviewed import credit public. Review these and any embedded file metadata first. Public JSON omits staff accounts, private source history, submission filenames and hashes. Revocation cannot recall downloaded copies. Use an Authorization bearer header for personalized feeds to avoid leaving API keys in URLs.

### Import a folder or update a website asset

Open **Submit artwork → Bulk import**. Select or drop up to 1,000 files, including subfolders. Supported formats are PNG, JPEG, GIF, SVG, WebM, WebP and still AVIF. Each file must fit the 125 MiB upload limit and media validation. WebP animations are limited to 1,024 frames and 256 million total canvas pixels. Resized WebP and AVIF previews are PNG stills. The downloadable WebP retains its animation.

Review the suggested asset names before sending. A name can eventually appear in a public build. Remove private notes. Choose one ordinary shared tag and a batch rating, change any individual ratings and confirm reuse permission. **Keep both** gives a matching name a new suffix. **Add version** keeps the original asset ID and name. Only the original uploader with current upload access, an Art lead or an admin can add versions to artwork they can see.

An identical file is skipped. Tag editors can apply the shared tag to matching images they can edit. Check the public count first. Those tags become visible immediately on published images.

Keep the tab open while files transfer. Processing continues after acceptance. To resume, open **Resume a saved batch** on the same site with the same account and select the originals again. Changed files need a new batch. An interrupted file may transfer again from the beginning.

New versions start private. Open **Needs tagging**, check credit and artist restrictions, save at least three distinct tags including the rating, then choose **Mark ready**. Publication still requires **Make public** and confirmation. Use **Make private** on each published version you need to withdraw. See the [one-page guide](../output/pdf/fairbooru-bulk.pdf).

### Import from Booru

Anyone with `create_asset` can open **Upload → Import from Booru**. Paste a public Derpibooru image page, then choose **Fetch artwork**. Check the thumbnail, artist names and source links. Edit tags and description as needed. Keep the source artist tags and any original `edit` tag so the archive can enforce artist restrictions. Confirm you have permission to reuse the work for either visibility choice. A public post alone does not grant permission.

The preview expires after 15 minutes. If the original changes, fetch it again to review the new version. A successful submission stores a separate copy and follows the usual visibility and publication rules. There is no later synchronization with the source.

Both image APIs include `credit` only for an imported image the caller can already see. Show the names in `artists` beside the artwork and link the reviewed `sources` and original `post_url`. The latter points back to the post on the named `provider`. Artists or sources may be empty. These fields come from the reviewed post and stay independent of later tag edits.

See the [v2 service contract](../specs/003-invited-artists/contracts/janny.md), [seasonal verification checklist](../specs/005-volunteer-access/tasks.md) and [Azure deployment runbook](azure-deployment.md).

## Configure identity and grants

1. Use the internal Workspace OAuth client and the exact HTTPS callback for each site. Set `APP_ORIGIN` to `https://dev.fairbooru.org` or `https://fairbooru.org`, leave `FAIRBOORU_BASE_PATH` empty and set `GOOGLE_WORKSPACE_REDIRECT_URI` to that origin plus `/auth/google/callback`. Configure `GOOGLE_WORKSPACE_CLIENT_ID` and keep the Azure host's primary domain set to `GOOGLE_WORKSPACE_HOSTED_DOMAINS=snowpity.org`. Both Azure releases accept exactly `snowpity.org` and `marefair.org` as Google hosted domains. Non-Azure deployments use their configured list. Each deployment reads the shared Google client secret from its own Fairbooru vault. Keep the secret out of Git and host environment files.
2. The browser starts a CSRF-protected `POST /auth/google`. A verified Google subject binds to a stable local user ID, not an email address. Legacy sessions, seed passwords and API keys cannot authenticate a website member. Local account state and required TOTP still apply. The session expires no later than one hour or the verified ID token expiry, whichever is earlier. Workspace suspension can take effect at the next reauthentication; this is not instantaneous Google-side revocation.
3. For an existing local account, an operator independently verifies **both** the intended local ID and the Google issuer/subject, then uses `Philomena.Users.bind_workspace_subject(local_id, subject)` from trusted administrative maintenance. Do not select or link privileged users by email. Conflicting unbound legacy emails may need this explicit step. After full Workspace sign-in, a client can request the current member’s own issuer and subject with `GET /account/binding` and `Accept: application/json`. Share this reference only with authorized operators. Keep it out of tickets and logs. The Art role requires verification in Janny itself.
4. Set `FAIRBOORU_JANNY_ORIGIN` to the approved Janny HTTPS origin. Read each site's distinct `FAIRBOORU_JANNY_TOKEN` from its own dedicated vault. Keep the corresponding server-side references on Janny Tools. Coordinate rotation with both services and keep bodies, keys, private URLs and OAuth codes out of logs.

| Website capability | Effect; no other capability is implied                                                              |
| ------------------ | --------------------------------------------------------------------------------------------------- |
| `view_private`     | View private eligible metadata and media. Does not override hides, bans or filters.                 |
| `create_asset`     | Submit artwork privately. Public submission also requires `publish_asset` and confirmation.         |
| `edit_tags`        | Change ordinary tags on an eligible asset. Cannot assign visibility labels, publish or unlock tags. |
| `publish_asset`    | Publish or unpublish. Does not restore hidden/deleted assets.                                       |
| `delete_asset`     | Reversibly delete or restore an archive deletion. No hard purge or implicit grant to download.      |

**An existing private asset requires both the action grant and `view_private`.** The website resolves one fresh set of grants for the protected request. It checks the action and scopes the locked target to its current SQL visibility before changing anything. This also applies when restoring an archive deletion. Search, personal hides, filters and moderation cannot be bypassed by submitting an ID.

Creation has no existing target. A publisher with `create_asset` can submit publicly without `view_private`. A publisher without `view_private` may also make an eligible public image private. Private submissions and visibility changes return a neutral receipt when the new private image is out of reach. Uploading grants no access to later edits, publication, deletion or restoration. The [public API](../openapi.yaml) cannot perform any of these actions, even with a legacy administrator key or logged-in browser cookie.

## Cutover and rollback

For the initial archive cutover, keep all public ingress closed. Back up metadata and privately held objects. Apply migrations in order. Pre-archive assets start private even if legacy tags suggest otherwise. A curator must explicitly publish reviewed assets. Disable access to old app replicas, old session flows, caches and origins **before** reopening the new app. Complete the [media cutover](archive-media-delivery.md), including synthetic external checks against old full/download/thumbnail URLs, the primary bucket and every replica.

On an existing archive, the [plain label migration](../specs/009-artwork-visibility/plan.md) leaves all image visibility unchanged. Conflicting ordinary tags receive unique legacy names while retaining their IDs and relationships. Rolling back the constraint leaves those names in place.

The [archive router](../lib/philomena_web/archive_router.ex) explicitly admits individual routes. The existing public site rules and theme catalog are available without Janny. The [compatibility inventory](archive-compatibility.md) separates unavailable features needing scoped adapters from capabilities the approved model explicitly forbids; unavailable is **not** a decision to retire a feature. The read-only asset catalog computes scoped counts in SQL; unsupported search expressions return an error, and unsupported stored hiding filters fail closed.

If validation or the provider fails, keep private operations denied. Roll back only with ingress closed and old storage/cache paths still blocked. An older app binary does not understand visibility; do **not** serve it against migrated data or reopen password login as an emergency bypass. The service cannot recall bytes a viewer has already downloaded. Returning live service, configuring Google/Janny, and purging CDN caches are separate operator actions.
