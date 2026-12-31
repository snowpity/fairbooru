# Full-resolution artwork and reliable reads

An uploader needs an accepted large image to finish processing without an operator changing container limits. A viewer needs a reliable download after the archive has been quiet.

The previous media client and server serialized whole files in a single message. A synthetic 91,457,765-byte PNG exhausted the 448 MiB worker during analysis. A separate failure in the delivery path turned storage timeouts into empty 404 responses for existing public artwork.

## Acceptance

- Process a 15,739 × 6,300 PNG of that size and a 7,200 × 18,900 PNG under the existing production caps. Check processing flags, seven derivatives and the original dimensions. For fixtures requiring no normalization, compare the downloaded SHA-512 with the input.
- A failed storage copy retains the source. An interrupted command cannot install a partially transferred output.
- If an authorized read stalls, retry the same object version and byte interval once. Report a persistent outage before streaming with 503 and a retry delay. Once streaming has begun, abort an unrecoverable transfer.
- An unavailable, hidden or filtered image remains indistinguishable from a missing image to an unauthorized viewer. Keep browser, developer API and original or thumbnail access checks in place.

The file size limit, accepted formats, mandatory normalization, artist credit, roles, privacy defaults, environment prefixes and VM size stay unchanged. Gallery membership is catalog data and needs no schema change.
