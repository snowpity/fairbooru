defmodule PhilomenaWeb.LegacyTestEndpoint do
  @moduledoc """
  Test-only endpoint for inherited controller tests. It is never mounted by the
  application; public requests continue through `PhilomenaWeb.Endpoint`.
  """

  use Phoenix.Endpoint, otp_app: :philomena

  plug Plug.RequestId

  plug Plug.Parsers,
    parsers: [:urlencoded, {:multipart, file_length: 136_314_880}, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head

  plug Plug.Session,
    store: :cookie,
    key: "_philomena_legacy_test",
    signing_salt: "legacy-test-signing",
    encryption_salt: "legacy-test-encryption",
    same_site: "Lax"

  plug PhilomenaWeb.RenderTimePlug
  plug PhilomenaWeb.ReferrerPlug
  plug PhilomenaWeb.LastIpPlug
  plug PhilomenaWeb.Router
end
