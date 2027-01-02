defmodule Philomena.Archive.Janny do
  @moduledoc """
  Server-only Janny Tools client. Each operation has its own exact response
  contract. Neither redirects nor automatic retries can forward a credential
  or consume an invitation twice.
  """

  alias Philomena.Archive.Grants

  @base "/internal/fairbooru/v2/"
  # The client may be the first module to load these atoms on a cold release.
  @actions Map.new(
             ~w(view_private create_asset edit_tags publish_asset delete_asset)a,
             &{Atom.to_string(&1), &1}
           )
  @artist ~w(view_private create_asset edit_tags)
  @workspace_email ~r/\A[a-z0-9_-]+(?:\.[a-z0-9_-]+)*@(?:snowpity|marefair)\.org\z/

  def enabled?, do: Application.get_env(:philomena, :art_access, false)

  @doc "Allow only live Art leads before volunteer activation."
  def staging_leads?, do: Application.get_env(:philomena, :art_leads, false)

  @doc "Require a current lead appointment even when volunteer sign-in is closed."
  def lead_required?, do: enabled?() or staging_leads?()

  def resolve(:workspace, subject) when is_binary(subject) and byte_size(subject) in 1..255,
    do: resolve_subject(Philomena.Workspace.issuer(), subject, :workspace)

  def resolve(:developer, subject) when is_binary(subject) and byte_size(subject) in 1..255 do
    if enabled?(),
      do: resolve_subject(Philomena.Workspace.issuer(), subject, :developer),
      else: :error
  end

  def resolve(:volunteer, subject) do
    if uuid?(subject) do
      resolve_subject(Application.fetch_env!(:philomena, :archive_origin), subject, :volunteer)
    else
      :error
    end
  end

  def resolve(_, _), do: :error

  defp resolve_subject(issuer, subject, kind) do
    path = if kind == :developer, do: "developers/resolve", else: "grants/resolve"

    with {:ok, %{status: 200} = response} <-
           post(@base <> path, %{issuer: issuer, subject: subject}),
         {:ok, %{"active" => active, "version" => version, "grants" => grants} = data} <-
           decode(response),
         true <- is_boolean(active),
         true <- is_integer(version) and version >= 0,
         {:ok, actions} <- decode_grants(grants),
         true <- valid_decision?(data, kind) do
      decision = %{active: active, version: version, grants: actions}
      # A direct Workspace assignment can have every permission. Only a
      # full role decision establishes Art leadership or administration.
      if kind == :workspace and active and not Map.has_key?(data, "kind") and
           length(actions) == map_size(@actions) do
        {:ok, Map.put(decision, :art_manager, true)}
      else
        {:ok, decision}
      end
    else
      _ -> :error
    end
  end

  defp decode_grants(grants) when is_list(grants) do
    if Enum.uniq(grants) == grants and Enum.all?(grants, &Map.has_key?(@actions, &1)) do
      {:ok, Enum.map(grants, &Map.fetch!(@actions, &1))}
    else
      :error
    end
  end

  defp decode_grants(_), do: :error

  # Only an explicitly marked Google assignment may carry a custom set of
  # permissions. Keep ordinary role, developer and volunteer decisions strict.
  defp valid_decision?(%{"kind" => "workspace_grant"} = data, :workspace)
       when map_size(data) == 4 do
    enabled?() and data["active"] and data["version"] > 0 and data["grants"] != []
  end

  defp valid_decision?(data, _) when map_size(data) != 3, do: false
  defp valid_decision?(%{"active" => false, "grants" => []}, _), do: true

  defp valid_decision?(%{"active" => true, "version" => version, "grants" => grants}, :workspace) do
    version > 0 and
      (length(grants) == map_size(@actions) or
         (enabled?() and Enum.sort(grants) == Enum.sort(@artist)))
  end

  defp valid_decision?(
         %{"active" => true, "version" => version, "grants" => ["view_private"]},
         :developer
       ),
       do: version > 0

  defp valid_decision?(%{"active" => true, "version" => version}, :volunteer), do: version > 0
  defp valid_decision?(_, _), do: false

  @doc "Claim one courtesy email for an existing Workspace grant. There is no delivery report."
  def claim_workspace_notice do
    if enabled?(), do: fetch_workspace_notice(), else: :empty
  end

  defp fetch_workspace_notice do
    with {:ok, %{status: 200} = response} <- post(@base <> "workspace-notices/claim", %{}),
         {:ok, %{"email" => email, "grants" => grants} = data} when map_size(data) == 2 <-
           decode(response),
         true <- is_binary(email) and Regex.match?(@workspace_email, email),
         {size, _} when size <= 64 <- :binary.match(email, "@"),
         {:ok, [_ | _] = actions} <- decode_grants(grants) do
      {:ok, %{email: email, grants: actions}}
    else
      {:ok, %Req.Response{status: 204}} -> :empty
      _ -> :error
    end
  end

  def claim do
    with {:ok, %{status: 200} = response} <-
           post(@base <> "invitations/claim", %{includeExpiry: true}),
         {:ok,
          %{"subject" => subject, "email" => email, "version" => version, "expiresAt" => expiry} =
            data} <- decode(response),
         true <-
           map_size(data) == 4 and uuid?(subject) and is_binary(email) and
             byte_size(email) in 3..160,
         true <- is_integer(version) and version > 0,
         true <- is_binary(expiry),
         {:ok, deadline, 0} <- DateTime.from_iso8601(expiry),
         deadline = DateTime.truncate(deadline, :second),
         remaining = DateTime.diff(deadline, DateTime.utc_now(:second)),
         true <- remaining > 0 and remaining <= 72 * 3600 do
      {:ok, %{subject: subject, email: email, version: version, expires_at: deadline}}
    else
      {:ok, %Req.Response{status: 204}} -> :empty
      _ -> :error
    end
  end

  def report(subject, version, status) when status in ~w(sent failed) do
    send_report(%{subject: subject, version: version, status: status})
  end

  def report(subject, version, "accepted", name) when is_binary(name) do
    send_report(%{subject: subject, version: version, status: "accepted", displayName: name})
  end

  defp send_report(body) do
    case post(@base <> "invitations/report", body) do
      {:ok, %{status: 204}} -> :ok
      {:ok, %{status: 409}} -> :stale
      _ -> :error
    end
  end

  defp uuid?(id) when is_binary(id) and byte_size(id) == 36, do: Ecto.UUID.cast(id) == {:ok, id}
  defp uuid?(_), do: false

  @doc "Check both sides of the service authentication boundary without claiming mail."
  def verify! do
    Application.load(:philomena)
    {:ok, _} = Application.ensure_all_started(:req)
    subject = Ecto.UUID.generate()
    payload = %{issuer: Application.fetch_env!(:philomena, :archive_origin), subject: subject}

    with {:ok, %{status: 401}} <- post(@base <> "grants/resolve", payload, "invalid-" <> subject),
         {:ok, %{active: false, grants: [], version: 0}} <- resolve(:volunteer, subject) do
      :ok
    else
      _ -> raise "Janny service verification failed"
    end
  end

  @doc false
  def post(path, body, override \\ nil) do
    config = Application.get_env(:philomena, Grants, [])

    with {:ok, url} <- endpoint(config[:origin], path),
         token when is_binary(token) and byte_size(token) > 0 <- override || config[:credential],
         true <- not String.contains?(token, ["\r", "\n"]) do
      request =
        Req.new(config[:http_options] || [])
        |> Req.merge(
          url: url,
          auth: {:bearer, token},
          headers: [{"accept", "application/json"}],
          compressed: false,
          decode_body: false,
          redirect: false,
          retry: false,
          receive_timeout: 2_000,
          connect_options: [timeout: 2_000]
        )

      Req.post(request, json: body)
    else
      _ -> :error
    end
  end

  @doc false
  def decode(%Req.Response{body: raw} = response)
      when is_binary(raw) and byte_size(raw) <= 8192 do
    with [type] <- Req.Response.get_header(response, "content-type"),
         ["application/json" | _] <- type |> String.downcase() |> String.split(";", parts: 2) do
      JSON.decode(raw)
    else
      _ -> :error
    end
  end

  def decode(_), do: :error

  defp endpoint(origin, route) when is_binary(origin) do
    case URI.new(origin) do
      {:ok,
       %URI{scheme: "https", host: host, userinfo: nil, path: path, query: nil, fragment: nil} =
           uri}
      when is_binary(host) and host != "" and path in [nil, "", "/"] ->
        {:ok, URI.to_string(%{uri | path: route})}

      _ ->
        {:error, :invalid_origin}
    end
  end

  defp endpoint(_, _), do: {:error, :invalid_origin}
end
