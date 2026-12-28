defmodule PhilomenaProxy.Booru.HTTP do
  @moduledoc false
  alias Req.Response

  @agent "Fairbooru/1.0 (+https://fairbooru.org) image import"

  def get(url, mime, limit, refresh) do
    key = namespace() <> url

    with nil <- cached(key, refresh),
         {:ok, response} <- request(url, mime, limit, nil, refresh) do
      cache(key, response)
      {:ok, response.body}
    end
  end

  def download(url, mime, limit, file) do
    with {:ok, _} <- request(url, mime, limit, file, false), do: :ok
  end

  # Anonymous metadata and previews may be cached briefly if the provider
  # explicitly allows it. Never cache uploads or reuse metadata at confirmation.
  defp cached(key, true) do
    Redix.command!(:redix, ["DEL", key])
    nil
  end

  defp cached(key, false) do
    case Redix.command!(:redix, ["GET", key]) do
      nil -> nil
      data -> {:ok, data}
    end
  end

  # Keep cached public responses within the shared Valkey memory budget,
  # even if every allowed request asks for a different preview.
  defp cache(_key, %{body: body}) when byte_size(body) > 65_536, do: :ok

  defp cache(key, response) do
    directives = response |> Response.get_header("cache-control") |> Enum.join(",")
    age = List.first(Response.get_header(response, "age"), "0")

    with false <- Regex.match?(~r/no-cache|no-store|private/i, directives),
         [_, seconds] <- Regex.run(~r/(?:^|,)\s*max-age=(\d{1,10})(?:,|\s|$)/i, directives),
         {elapsed, ""} when elapsed >= 0 <- Integer.parse(age),
         ttl when ttl > 0 <- min(String.to_integer(seconds) - elapsed, 30) do
      Redix.command(:redix, ["SET", key, response.body, "EX", ttl])
    end
  end

  defp request(url, mime, limit, file, refresh) do
    headers = [{"user-agent", @agent}, {"accept", mime}, {"accept-encoding", "identity"}]
    headers = if refresh, do: [{"cache-control", "no-cache"} | headers], else: headers

    opts =
      :philomena
      |> Application.get_env(:req_options, [])
      |> Keyword.merge(
        url: url,
        headers: headers,
        redirect: false,
        retry: false,
        compressed: false,
        decode_body: false,
        connect_options: [timeout: 5_000],
        receive_timeout: 10_000,
        request_timeout: if(file, do: 60_000, else: 15_000),
        into: &chunk(&1, &2, limit, file)
      )

    with :ok <- origin(url),
         :ok <- reserve() do
      case Req.get(opts) do
        {:ok, response} -> validate(response, mime, limit)
        {:error, _} -> {:error, :unavailable}
      end
    end
  end

  defp origin("https://derpibooru.org/api/v1/json/images/" <> _), do: :ok
  defp origin("https://derpicdn.net/img/" <> _), do: :ok
  defp origin(_), do: {:error, :invalid_url}

  # Keep at most one full-size chunk in memory. A missing or inaccurate
  # Content-Length never lifts the streaming cap.
  defp chunk({:data, bytes}, {req, response}, limit, file) do
    count = Response.get_private(response, :booru_bytes, 0) + byte_size(bytes)
    response = Response.put_private(response, :booru_bytes, count)

    cond do
      response.status != 200 or count > limit ->
        {:halt, {req, response}}

      is_nil(file) ->
        {:cont, {req, %{response | body: response.body <> bytes}}}

      :file.write(file, bytes) == :ok ->
        {:cont, {req, response}}

      true ->
        {:halt, {req, %{response | body: :write_failed}}}
    end
  end

  defp validate(%Response{status: 200} = response, mime, limit) do
    count = Response.get_private(response, :booru_bytes, 0)
    length = Response.get_header(response, "content-length")

    cond do
      response.body == :write_failed ->
        {:error, :unavailable}

      count > limit ->
        {:error, :too_large}

      count == 0 or length not in [[], [Integer.to_string(count)]] ->
        {:error, :invalid_response}

      Response.get_header(response, "content-encoding") not in [[], ["identity"]] ->
        {:error, :invalid_response}

      content_type(response) != mime ->
        {:error, :unsupported}

      true ->
        {:ok, response}
    end
  end

  defp validate(%Response{status: status} = response, _, _) do
    delay = retry_seconds(response)

    cond do
      status == 500 and Response.get_private(response, :booru_bytes, 0) == 0 ->
        pause(max(900, delay))

      status in [429, 501] or delay > 0 ->
        pause(max(5, delay))

      true ->
        {:error, :unavailable}
    end
  end

  defp content_type(response) do
    case Response.get_header(response, "content-type") do
      [value] ->
        value |> String.split(";", parts: 2) |> hd() |> String.trim() |> String.downcase()

      _ ->
        nil
    end
  end

  defp retry_seconds(response) do
    ceil((Response.get_retry_after(response) || 0) / 1000)
  rescue
    ArgumentError -> 0
    CaseClauseError -> 0
  end

  # One shared budget for API and media across uploaders. Two adjacent
  # five-second windows together cannot exceed the provider's 30 requests.
  defp reserve do
    bucket = namespace() <> "requests"

    [paused, count, _] =
      Redix.pipeline!(:redix, [
        ["EXISTS", namespace() <> "paused"],
        ["INCR", bucket],
        ["EXPIRE", bucket, 5, "NX"]
      ])

    if paused == 0 and count <= 15, do: :ok, else: {:error, :rate_limited}
  end

  defp pause(seconds) do
    key = namespace() <> "paused"

    Redix.pipeline!(:redix, [
      ["SET", key, "1", "EX", seconds, "NX"],
      ["EXPIRE", key, seconds, "GT"]
    ])

    {:error, :rate_limited}
  end

  # Req.Test stubs are owned by the test process, including its cooldowns.
  defp namespace do
    if Application.get_env(:philomena, :req_options, [])[:plug] do
      "booru:test:#{inspect(self())}:"
    else
      "booru:derpibooru:"
    end
  end
end
