defmodule Philomena.Archive.Janny do
  @moduledoc """
  Server-only Janny Tools client. Each operation has its own exact response
  contract. Neither redirects nor automatic retries can forward a credential
  or consume an invitation twice.
  """

  alias Philomena.Archive.Grants

  @base "/internal/fairbooru/v2/"
  @actions ~w(view_private create_asset edit_tags publish_asset delete_asset)
  @artist ~w(view_private create_asset edit_tags)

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
         true <- map_size(data) == 3 and is_boolean(active) and is_list(grants),
         true <- is_integer(version) and version >= 0,
         true <- Enum.uniq(grants) == grants and Enum.all?(grants, &(&1 in @actions)),
         true <- valid_decision?(active, version, grants, kind) do
      {:ok,
       %{active: active, version: version, grants: Enum.map(grants, &String.to_existing_atom/1)}}
    else
      _ -> :error
    end
  end

  defp valid_decision?(false, _, [], _), do: true

  defp valid_decision?(true, version, grants, :workspace) do
    version > 0 and
      (length(grants) == length(@actions) or
         (enabled?() and Enum.sort(grants) == Enum.sort(@artist)))
  end

  defp valid_decision?(true, version, ["view_private"], :developer), do: version > 0

  defp valid_decision?(true, version, _, :volunteer), do: version > 0
  defp valid_decision?(_, _, _, _), do: false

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
