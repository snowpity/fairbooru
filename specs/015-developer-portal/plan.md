# Implementation

Keep `/account/developer` and the existing key forms in `DeveloperKeyController`. Use `Archive.DeveloperKeys.load_key/1` to check the separate developer grant for an Art session on My account. The portal still checks the grant independently. No lookup is added to normal image browsing.

Render route descriptions, synthetic responses and complete scripts with `DeveloperKeyView` and `DeveloperExamples`. Build examples from the configured Fairbooru environment and mount prefix. Keep the one-time key input outside the copy targets. The archive entry point enables the local command builder and clipboard controls. The server-rendered reference and examples work without JavaScript.

Use the existing [API contract](../../openapi.yaml). A public build sends no credentials. Preview requests use a server environment secret only on the developer API. Do not follow redirects with credentials. Keep preview downloads and metadata in a temporary directory. An explicit batch download processes files sequentially. Public output includes published files and reviewed credits.

Verify with controller and browser tests, a local build using synthetic API responses, and fixture captures at desktop and phone widths. Reverting both presentation changes restores the earlier page and guide without affecting keys, workers, storage or uploads.
