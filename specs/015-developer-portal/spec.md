# Website developer portal

The existing [key controller](../../lib/philomena_web/controllers/developer_key_controller.ex) lets a provisioned Workspace developer issue a personal read-only key. The previous page listed one search request. A website contributor needs to get from a shared tag to a working build without searching the repository for examples.

## Scenarios

- A developer can open the portal from the navigation or My account. Someone using an Art session with a separate developer grant can find it from My account. Art permissions alone never grant access. Denied users keep the existing access page.
- A contributor can prepare a public search, read metadata by asset name or ID, then download the current published file. Switching to a private preview uses the developer routes and a build secret reference. A version number pins both requests. The builder neither contacts the API nor reads a personal key.
- A contributor can copy a complete script for a public release, protected preview or paginated batch. The scripts retain reviewed credits with each file and use the download path returned for that version. A missing pin must fail the build.
- The page explains legacy images, common errors, version replacement and keeping unpublished output private. The one-page guide and Janny Tools Help link back to it.

## Boundaries

Keep the current key lifecycle, Workspace session checks, API responses, visibility rules and viewer filters. Do not upload or publish through the portal. Do not change the database, configure a build provider or provision any person.
