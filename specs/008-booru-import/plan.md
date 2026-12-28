# Import design and compatibility

## Request and data flow

- `GET /images/new?from=booru` opens the remote option. The browser submits CSRF-protected forms to `POST /images/import/preview` and `POST /images/import`. Both require the current `create_asset` grant.
- [Booru](../../lib/philomena_proxy/booru.ex) recognizes a numeric post on the permitted site. Anonymous requests use a fixed API origin, a validated CDN path tied to the ID, timeouts, byte limits, type checks, rate limits and no redirects. Only a small preview is returned to the browser. To support a new provider, add its exact page grammar, API and media host checks, normalize the same post fields, and extend credit validation, labels, tests and [OpenAPI](../../openapi.yaml).
- [BooruImport](../../lib/philomena/images/booru_import.ex) binds a 15-minute review to the uploader. Confirmation rechecks public availability and the reviewed version. A change requires another review. The normal [Images](../../lib/philomena/images.ex) transaction enforces ratings, canonical tags, artist rules, duplicates and privacy. Standard upload workers create independent media in the current environment.
- [Migration](../../priv/repo/migrations/20261228000001_add_image_import_credit.exs) adds optional `images.import_credit` and a unique index on the canonical post link. No backfill. A reviewed credit contains provider, post URL, artists and source links. The API omits the optional field for other assets. Keep the additive column on application rollback so existing attribution is preserved.

## Constitution check

Use existing archive grants, storage and search. No new public write route, network credential, service or deployment setting. Visibility applies before serialization. Reviewers see public attribution before submitting. The local file form remains available. Use synthetic assets for help and automated checks. Check development before promoting the same build.
