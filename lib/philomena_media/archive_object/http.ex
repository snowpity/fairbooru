defmodule PhilomenaMedia.ArchiveObject.HTTP do
  @moduledoc false
  @behaviour ExAws.Request.HttpClient
  require Logger

  @limit 1_048_576
  @read_timeouts [
    # Reconnect after a quiet period rather than reusing sockets indefinitely.
    finch: [conn_max_idle_time: 30_000, conn_opts: [transport_opts: [timeout: 2_500]]],
    receive_timeout: 4_000,
    request_timeout: 6_000
  ]

  def limit, do: @limit

  # ExAws signs the request. Limit the body at the HTTP boundary too: a
  # misconfigured origin that ignores Range must not fill a BEAM process.
  @impl true
  def request(method, url, body, headers, http_opts) do
    options =
      :philomena
      |> Application.get_env(:archive_media_req_options, [])
      |> Keyword.merge(
        method: method,
        url: url,
        body: body,
        headers: headers,
        redirect: false,
        retry: false,
        compressed: false,
        decode_body: false,
        into: &collect/2
      )

    result =
      if method in [:head, :get] and http_opts[:archive_read] == true do
        read(Keyword.merge(options, @read_timeouts), 1)
      else
        Req.request(options)
      end

    case result do
      {:ok, %{status: status, headers: headers, body: bytes}} ->
        headers = for {k, values} <- headers, v <- List.wrap(values), do: {k, v}
        {:ok, %{status_code: status, headers: headers, body: bytes}}

      {:error, reason} ->
        {:error, %{reason: reason}}
    end
  end

  # Repeat only this signed HEAD or If-Match range. A fresh response accumulator
  # discards any partial bytes. Never sleep on an origin-supplied Retry-After.
  defp read(options, attempt) do
    result = Req.request(options)

    case transient(result) do
      nil ->
        # ExAws logs the object URL for transport errors. Keep invalid reads
        # private, including oversized responses rejected by collect/2.
        case result do
          {:ok, %{status: status}} when status in 200..299 or status in 400..599 -> result
          _ -> {:ok, %Req.Response{status: 400}}
        end

      class ->
        Logger.warning(
          "Archive origin method=#{options[:method]} transient=#{class} attempt=#{attempt}"
        )

        if attempt == 1 and not backoff_requested?(result) do
          Process.sleep(75 + :rand.uniform(75))
          read(options, attempt + 1)
        else
          {:ok, %Req.Response{status: 503}}
        end
    end
  end

  defp transient({:ok, %{status: status}}) when status in [408, 429, 500, 502, 503, 504],
    do: status

  defp transient({:error, %Req.TransportError{reason: reason}})
       when reason in [:timeout, :closed, :econnreset, :econnrefused, :etimedout],
       do: reason

  defp transient({:error, %Req.HTTPError{reason: reason}})
       when reason in [:unprocessed, :pool_not_available, :connection_closed, :disconnected],
       do: reason

  defp transient(_), do: nil

  defp backoff_requested?({:ok, response}),
    do: Req.Response.get_header(response, "retry-after") != []

  defp backoff_requested?(_), do: false

  defp collect({:data, part}, {req, resp}) do
    if Req.Response.get_header(resp, "content-encoding") in [[], ["identity"]] and
         byte_size(resp.body) + byte_size(part) <= @limit do
      {:cont, {req, %{resp | body: resp.body <> part}}}
    else
      {:halt, {req, RuntimeError.exception("invalid or oversized archive origin response")}}
    end
  end
end
