# Janny Tools → Fairbooru staff grant contract

[Machine-readable contract](janny-grants.openapi.yaml). This internal operation is not part of Fairbooru's public API.

Fairbooru calls `POST /internal/fairbooru/v1/grants/resolve` on the configured Janny origin over authenticated HTTPS. Use a dedicated `Authorization: Bearer <service credential>` and `Content-Type: application/json`. Set the credential outside source control. No redirects, user token forwarding, browser access to the service, or positive cache between requests.

```json
{ "issuer": "https://accounts.google.com", "subject": "fictional-google-sub" }
```

Only the verified Google issuer and subject are inputs. Do not query by email, local user ID, request-supplied subject or display name. An operator may pre-bind the subject before the user's first Fairbooru visit.

| Result                                                                                      | Meaning                                                                                                                   |
| ------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `200 {"grants":["view_private","create_asset","edit_tags","publish_asset","delete_asset"]}` | Independent allowlisted actions. Any subset is valid; none implies any other.                                             |
| `200 {"grants":[]}`                                                                         | Verified service caller, no matching person or no grants.                                                                 |
| `400`                                                                                       | Malformed request.                                                                                                        |
| `401`                                                                                       | Missing/invalid service credential.                                                                                       |
| Other non-success, network failure or invalid response                                      | No staff access. Do not salvage recognized names out of an invalid response, follow redirects, or reuse a previous allow. |

Fairbooru uses **one fresh response per protected request**. The action grant authorizes the operation, not access to arbitrary targets. Fairbooru also requires `view_private` in that same response if the locked, pre-change SQL target is private. This applies to edit, publish/unpublish and reversible delete/restore. Do not call Janny separately for each permission, infer access from upload ownership, or send an asset ID to this service. Creating a new private asset requires only `create_asset`; it does not confer subsequent access. A public-to-private transition does not require the actor to read the resulting private record.

This service is not an authentication callback, public catalog dependency, role directory or account-provisioning API. Log a diagnostic on failure without bearer credentials, response bodies, subjects or artwork.
