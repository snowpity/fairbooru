defmodule PhilomenaMedia.ArchiveObject.HTTP do
  @moduledoc false
  @behaviour ExAws.Request.HttpClient
  @limit 1_048_576

  def limit, do: @limit

  # ExAws signs the request. Limit the body at the HTTP boundary too: a
  # misconfigured origin that ignores Range must not fill a BEAM process.
  @impl true
  def request(method, url, body, headers, _http_opts) do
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

    case Req.request(options) do
      {:ok, %{status: status, headers: headers, body: bytes}} ->
        headers = for {k, values} <- headers, v <- List.wrap(values), do: {k, v}
        {:ok, %{status_code: status, headers: headers, body: bytes}}

      {:error, reason} ->
        {:error, %{reason: reason}}
    end
  end

  defp collect({:data, part}, {req, resp}) do
    if Req.Response.get_header(resp, "content-encoding") in [[], ["identity"]] and
         byte_size(resp.body) + byte_size(part) <= @limit do
      {:cont, {req, %{resp | body: resp.body <> part}}}
    else
      {:halt, {req, RuntimeError.exception("invalid or oversized archive origin response")}}
    end
  end
end
