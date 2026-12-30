# Browser access checks

- [x] **1. Sign-in.** Connect the existing forms to known destinations. Cover Google callback failure and success, volunteer login, second-factor completion and mounted paths in the [Workspace](../../test/philomena_web/controllers/workspace_controller_test.exs) and [volunteer](../../test/philomena_web/controllers/volunteer_controller_test.exs) suites.
- [x] **2–3. Website.** Add a self-service account page and shared guidance. Exercise signed-out and expired sessions, insufficient grants, unavailable artwork and invalid links in [browser tests](../../test/philomena_web/controllers/archive_access_page_test.exs).
- [x] **4. Compatibility.** Check the binding response, developer authentication challenge, public API, media and unsupported routes alongside the browser tests.
- [x] Refresh the [access instructions](../../docs/archive-access.md) and [developer guide](../../docs/guides/README.md) using fixtures. Check the sign-in prompt at phone and desktop sizes and inspect the one-page PDF.
