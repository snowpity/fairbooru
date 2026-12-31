# Processing and release

Use the existing storage adapter for signed 8 MiB multipart writes and file-backed downloads. Abort incomplete transfers. Require all configured targets to confirm a copy before removing a source.

Send files over the private media socket in sequential 1 MiB requests. One connection owns one temporary directory and one invocation deadline. Limit frames to 8 MiB, inputs to 32 files and aggregate bytes to 512 MiB in each direction. Check content hashes before returning changed files and replace each local file only after its entire output arrives. The media server and application must be built, promoted and rolled back together.

Retain thumbnailing, color and orientation work. Skip the optional second PNG compression pass above 32 MiB or 40 million pixels, and reuse the metadata from the mandatory pass when the original stays unchanged.

Use the [private media delivery contract](../../docs/archive-media-delivery.md) for finite timeouts, connection reuse and retries. Discard the failed response before retrying. Logs record method, failure class and attempt only.

No new service, permissions or production test artwork are required. Promote the same tested app and media digests from development. Check public media after an idle interval and monitor both containers for restarts.
