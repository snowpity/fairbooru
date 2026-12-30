# Help visitors open shared Fairbooru links

## Acceptance cases

1. **Signed-out visitor.** A protected browser link explains how to sign in and offers published artwork. A developer link leads to Workspace sign-in. Other destinations support the existing volunteer and Workspace sign-in methods when enabled. Successful sign-in returns to the requested screen after any required second factor.
2. **Signed-in visitor.** Account and profile links show the visitor’s own account. A person without permission sees who can help. An expired session cannot display account details. A missing or inaccessible image gives the same neutral page without artwork metadata.
3. **Failed request.** A broken link, failed Google sign-in, invalid search or rejected submission gives a useful next step. No submitted operation is replayed after sign-in. Do not copy arbitrary links, form data or callback parameters into return links.
4. **Software client.** Existing API, binding JSON, media, theme and feed contracts stay intact. Access rules and HTTP error statuses remain in force.

Public profiles, new grants and changes to the invitation process are outside this change.
