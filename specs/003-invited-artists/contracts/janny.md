# Janny service v2

Each call is an HTTPS JSON POST under `/internal/fairbooru/v2/`. The bearer credential selects one deployment. Never forward a browser cookie, password or link. Redirects and automatic HTTP retries are disabled. Responses are private and must not be cached. HTTP 401 rejects a bad service credential. Treat unrecognized responses as denial or failed delivery.

| Path                 | Request                                                                                                     | Response                                                                                                                |
| -------------------- | ----------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| `grants/resolve`     | `issuer` and `subject`                                                                                      | 200 with a boolean `active`, integer `version` and array `grants`                                                       |
| `invitations/claim`  | `{"includeExpiry":true}`                                                                                    | 204 if idle, or 200 with the canonical UUID `subject`, `email`, positive integer `version` and UTC ISO 8601 `expiresAt` |
| `invitations/report` | `subject`, `version` and `status` of `sent`, `failed` or `accepted`. Only acceptance includes `displayName` | 204 when recorded, 409 on stale or conflicting state                                                                    |

Google uses `https://accounts.google.com` with an opaque, case-sensitive provider subject. A current Art appointment returns all five [capabilities](../../../docs/archive-access.md). A volunteer uses the exact deployment origin and canonical lowercase UUID. The active generation must match the one observed at login. No decision is saved as an entitlement in a cookie. Missing or inactive subjects return false, zero and an empty list.

A claim leases a pending delivery for five minutes. Janny limits failed deliveries to five attempts with increasing delays. A resend changes the generation. The original invitation expires in 72 hours even if the worker claims it late. Fairbooru emails a local single-use link and sends the accepted display name only after local validation. Recovery uses no additional Janny endpoint.

Upgrade Janny first. Older clients posting an empty object continue to receive the three original fields. Updated workers require the deadline, truncate fractional seconds for PostgreSQL and reject missing, expired or overlong claims. Janny checks this deadline again at acceptance.
