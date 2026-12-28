# Import a public booru post

## Scope

The archive already accepts local files and treats creation, private viewing and publication as separate grants. The first remote source is Derpibooru. Anyone who can submit a file can import a post, including invited artists. No additional API key or role is needed.

## Acceptance

1. **P1 — Review before submission.** On Upload, select Import from Booru and paste one public image page. See a thumbnail, dimensions, tags, description, artist credit, source links and original post. No archive record exists yet. A bad link or unavailable post gives a useful explanation.
2. **P1 — Submit privately.** Edit tags or description and confirm permission to reuse the artwork. Preserve source artist and edit tags for local restrictions. Fetch the file only after confirmation. Reject revoked access, a changed post, an invalid rating, a duplicate or failed media analysis. A successful receipt grants no additional access.
3. **P2 — Credit the source.** On an accessible image page, show the reviewed credit. Return the same credit in eligible image API responses. Private source history stays private. Existing uploads still work without credit.

Exclude bulk copying, remote login, comments, votes, uploader accounts, automatic publishing, arbitrary URL fetching and ongoing synchronization.
