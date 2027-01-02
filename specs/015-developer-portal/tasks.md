# Verification

- [x] Check developer navigation, combined Art and developer access, denied sessions and one-time key rendering in `test/philomena_web/controllers/developer_key_controller_test.exs`.
- [x] Cover command generation, valid and invalid pins, tag encoding, public defaults and manual clipboard fallback in `assets/js/__tests__/archive-developer.spec.ts`.
- [x] Exercise the rendered scripts against offline responses with `test/philomena_web/views/developer_examples_test.exs` and `developer_examples.mjs`. Include pagination, legacy files, exact pins, authorization failures and cross-origin download rejection.
- [x] Verify portal fixtures with `docs/guides/capture/screens.cjs`, regenerate the one-page developer guide and update Janny Tools Help and its browser assertions.
