defmodule Philomena.Workspace do
  @moduledoc """
  Verifies Google Workspace membership using Google's OIDC authorization code flow.
  No email lookup, userinfo fallback, refresh token or grant-service call participates.

  Configure `GOOGLE_WORKSPACE_CLIENT_ID`, `GOOGLE_WORKSPACE_CLIENT_SECRET`,
  `GOOGLE_WORKSPACE_REDIRECT_URI` (the registered HTTPS `/auth/google/callback` URL)
  and `GOOGLE_WORKSPACE_HOSTED_DOMAINS` (comma-separated literal domains).
  Sessions end at ID-token expiry or one hour, whichever comes first. Changes
  made only in Google's directory take effect no later than the next sign-in;
  disable the local account or revoke its sessions to cut access sooner.
  """

  alias Assent.Strategy.{Google, OIDC}
  alias Philomena.{Multi, Repo}
  alias Philomena.Workspace.LoginState
  import Ecto.Query

  @issuer "https://accounts.google.com"
  @flow_seconds 300
  @session_seconds 3600

  defmodule Identity do
    @enforce_keys [:subject, :email, :domain, :expires_at]
    @derive {Inspect, only: []}
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            subject: String.t(),
            email: String.t(),
            domain: String.t(),
            expires_at: integer()
          }
  end

  @doc "Canonical issuer for all stored subjects and self-service binding references."
  @spec issuer() :: String.t()
  def issuer, do: @issuer

  @doc "Maximum non-renewable local session lifetime, independent of cookie expiry."
  @spec session_seconds() :: pos_integer()
  def session_seconds, do: @session_seconds

  @doc "Generates fresh state, nonce and S256 PKCE parameters for one browser."
  @spec authorize() :: {:ok, String.t(), map()} | {:error, :unavailable}
  def authorize do
    with {:ok, config} <- provider_config(),
         {:ok, %{url: url, session_params: params}} <- OIDC.authorize_url(config),
         {:ok, _} <- register_state(params.state) do
      {:ok, url, params}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "Exchanges a session-bound callback for a verified identity, never exposing tokens."
  @spec authenticate(map() | nil, map()) :: {:ok, Identity.t()} | {:error, :unauthorized}
  def authenticate(
        %{state: state, nonce: nonce, code_verifier: verifier} = stored,
        %{"code" => code, "state" => supplied} = params
      )
      when is_binary(state) and is_binary(nonce) and is_binary(verifier) and
             is_binary(code) and byte_size(code) > 0 and is_binary(supplied) do
    with true <- Plug.Crypto.secure_compare(state, supplied),
         true <- consume_state(state),
         false <- Map.has_key?(params, "error"),
         {:ok, config} <- provider_config(),
         {:ok, %{user: %Identity{} = identity}} <-
           config |> Keyword.put(:session_params, stored) |> OIDC.callback(params, __MODULE__) do
      {:ok, identity}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def authenticate(_flow, _params), do: {:error, :unauthorized}

  # Clearing an encrypted cookie alone cannot consume an older copy of that cookie.
  # SQL lets only one callback (on any application node) exchange this challenge.
  defp register_state(state) do
    now = System.system_time(:second)

    Multi.new()
    |> Multi.delete_all(:expired, from(s in LoginState, where: s.expires_at <= ^now))
    |> Multi.insert(:state, %LoginState{
      digest: :crypto.hash(:sha256, state),
      expires_at: now + @flow_seconds
    })
    |> Multi.transact()
  end

  defp consume_state(state) do
    now = System.system_time(:second)
    {count, _} = Repo.delete_all(from(s in state_query(state), where: s.expires_at > ^now))
    count == 1
  end

  @doc "Discards a pending browser challenge when the flow is replaced, denied or logged out."
  @spec discard_flow(map() | nil) :: :ok
  def discard_flow(%{state: state}) when is_binary(state) do
    Repo.delete_all(state_query(state))
    :ok
  end

  def discard_flow(_), do: :ok

  defp state_query(state) do
    digest = :crypto.hash(:sha256, state)
    from s in LoginState, where: s.digest == ^digest
  end

  # Assent's OAuth2 callback invokes fetch_user/2 after exchanging the code.
  # Keep the verified numeric expiry; the default strategy strips it from userinfo.
  @doc false
  def fetch_user(config, %{"id_token" => token}) when is_binary(token) do
    with {:ok, %{claims: claims}} <- OIDC.validate_id_token(config, token),
         %{
           "sub" => subject,
           "email" => email,
           "email_verified" => true,
           "hd" => domain,
           "iat" => issued_at,
           "exp" => expires_at
         } <- claims,
         true <- valid_subject?(subject) and is_binary(email) and String.trim(email) != "",
         true <- allowed_domain?(domain),
         now = System.system_time(:second),
         true <- is_integer(issued_at) and issued_at in (now - @flow_seconds)..(now + 60),
         true <- is_integer(expires_at) and expires_at > now do
      {:ok,
       %Identity{
         subject: subject,
         email: email,
         domain: domain,
         expires_at: min(expires_at, now + @session_seconds)
       }}
    else
      _ -> {:error, :unauthorized}
    end
  rescue
    # Assent's constant-time nonce comparison expects two binaries. A malformed
    # signed claim must fail closed just like an incorrectly signed ID token.
    FunctionClauseError -> {:error, :unauthorized}
  end

  def fetch_user(_config, _token), do: {:error, :unauthorized}

  @doc "Google subjects are opaque case-sensitive ASCII strings, never email locators."
  @spec valid_subject?(term()) :: boolean()
  def valid_subject?(subject) when is_binary(subject),
    do: byte_size(subject) in 1..255 and Regex.match?(~r/\A[!-~]+\z/, subject)

  def valid_subject?(_subject), do: false

  @doc "Matches the signed hosted domain against configured literal DNS names, not suffixes."
  @spec allowed_domain?(term()) :: boolean()
  def allowed_domain?(domain) when is_binary(domain) do
    Regex.match?(~r/\A[a-z0-9-]+(?:\.[a-z0-9-]+)+\z/i, domain) and
      String.downcase(domain) in hosted_domains()
  end

  def allowed_domain?(_domain), do: false

  defp hosted_domains do
    settings()
    |> Keyword.get(:hosted_domains, [])
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

  defp settings, do: Application.get_env(:philomena, __MODULE__, [])

  defp provider_config do
    opts = settings()

    with id when is_binary(id) and id != "" <- opts[:client_id],
         secret when is_binary(secret) and secret != "" <- opts[:client_secret],
         uri when is_binary(uri) <- opts[:redirect_uri],
         %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil}
         when is_binary(host) and host != "" <- URI.parse(uri),
         [_ | _] <- hosted_domains() do
      http_opts =
        Keyword.merge(opts[:http_options] || [],
          retry: false,
          redirect: false,
          receive_timeout: 5_000,
          connect_options: [timeout: 5_000]
        )

      {:ok,
       Keyword.merge(Google.default_config([]),
         base_url: @issuer,
         client_id: id,
         client_secret: secret,
         redirect_uri: uri,
         authorization_params: [scope: "email", prompt: "select_account"],
         id_token_signed_response_alg: "RS256",
         state: true,
         nonce: true,
         code_verifier: true,
         http_adapter: {Assent.HTTPAdapter.Req, http_opts}
       )}
    else
      _ -> {:error, :unavailable}
    end
  end
end
