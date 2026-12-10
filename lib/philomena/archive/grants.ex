defmodule Philomena.Archive.Grants do
  @moduledoc """
  Janny capabilities for verified website actors. Public operations do not call this
  module. A successful decision belongs to the calling operation, never the session.
  """

  alias Philomena.Attribution.Actor
  alias Philomena.Users.User
  require Logger

  @issuer "https://accounts.google.com"
  @path "/internal/fairbooru/v1/grants/resolve"
  @actions ~w(view_private create_asset edit_tags publish_asset delete_asset)a
  @grants Enum.map(@actions, &Atom.to_string/1)
  @type grant :: :view_private | :create_asset | :edit_tags | :publish_asset | :delete_asset
  @type grants :: [grant()]

  @spec allowed?(Actor.t(), grant()) :: boolean()
  def allowed?(%Actor{} = actor, grant) when grant in @actions,
    do: grant in for_operation(actor)

  def allowed?(%Actor{}, _grant), do: false

  @doc "Resolve all grants once for this operation. Unverified actors and failures have no grants."
  @spec for_operation(Actor.t()) :: grants()
  def for_operation(%Actor{
        user: %User{
          google_subject: sub,
          confirmed_at: confirmed,
          deleted_at: nil,
          locked_at: nil
        },
        workspace_subject: sub,
        ban: nil
      })
      when is_binary(sub) and byte_size(sub) in 1..255 and not is_nil(confirmed) do
    case resolve(sub) do
      {:ok, grants} ->
        grants
        |> Enum.map(&String.to_existing_atom/1)
        |> Enum.uniq()

      {:error, reason} ->
        Logger.warning("Fairbooru grant resolution failed: #{reason}")
        []
    end
  end

  def for_operation(%Actor{}), do: []

  defp resolve(sub) do
    config = Application.get_env(:philomena, __MODULE__, [])

    with {:ok, url} <- endpoint(config[:origin]),
         token when is_binary(token) and byte_size(token) > 0 <- config[:credential],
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

      case Req.post(request, json: %{issuer: @issuer, subject: sub}) do
        {:ok, %Req.Response{status: 200} = response} -> decode(response)
        {:ok, %{status: status}} -> {:error, "unexpected response (HTTP #{status})"}
        {:error, _error} -> {:error, :transport}
      end
    else
      _ -> {:error, :invalid_configuration}
    end
  end

  defp decode(%Req.Response{body: raw} = response)
       when is_binary(raw) and byte_size(raw) <= 8192 do
    with [content_type] <- Req.Response.get_header(response, "content-type"),
         ["application/json" | _] <-
           content_type |> String.downcase() |> String.split(";", parts: 2),
         {:ok, %{"grants" => grants} = body} when map_size(body) == 1 and is_list(grants) <-
           JSON.decode(raw),
         true <- Enum.all?(grants, &(&1 in @grants)) do
      {:ok, grants}
    else
      _ -> {:error, :invalid_response}
    end
  end

  defp decode(_response), do: {:error, :invalid_response}

  defp endpoint(origin) when is_binary(origin) do
    case URI.new(origin) do
      {:ok,
       %URI{scheme: "https", host: host, userinfo: nil, path: path, query: nil, fragment: nil} =
           uri}
      when is_binary(host) and host != "" and path in [nil, "", "/"] ->
        {:ok, URI.to_string(%{uri | path: @path})}

      _ ->
        {:error, :invalid_origin}
    end
  end

  defp endpoint(_), do: {:error, :invalid_origin}
end
