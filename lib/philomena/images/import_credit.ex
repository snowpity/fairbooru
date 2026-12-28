defmodule Philomena.Images.ImportCredit do
  @moduledoc """
  Attribution reviewed with a booru import. Kept separate from the image's
  private source history and from editable tags.
  """
  use Ecto.Schema

  @primary_key false
  embedded_schema do
    field :provider, :string
    field :post_url, :string
    field :artists, {:array, :string}
    field :sources, {:array, :string}
  end

  @type t :: %__MODULE__{}

  @spec build(map()) :: {:ok, t()} | {:error, :invalid_credit}
  def build(%{provider: "derpibooru", id: id, post_url: url, tags: tags, source_urls: sources})
      when is_integer(id) and id > 0 and is_list(tags) and is_list(sources) and
             length(sources) <= 20 do
    artists = for "artist:" <> name <- tags, do: String.trim(name)
    links = Enum.map(sources, &public_link/1)

    # Keep the entire credit small enough for the encrypted review token.
    if url == "https://derpibooru.org/images/#{id}" and length(artists) <= 128 and
         Enum.all?(artists, &valid_artist?/1) and nil not in links do
      {:ok,
       %__MODULE__{
         provider: "derpibooru",
         post_url: url,
         artists: Enum.uniq(artists),
         sources: Enum.uniq(links)
       }}
    else
      {:error, :invalid_credit}
    end
  end

  def build(_), do: {:error, :invalid_credit}

  def public_fields(nil), do: %{}

  def public_fields(%__MODULE__{} = credit) do
    %{credit: Map.take(credit, [:provider, :post_url, :artists, :sources])}
  end

  defp valid_artist?(name) do
    byte_size(name) in 1..255 and not Regex.match?(~r/[[:cntrl:]]/, name)
  end

  # Links are shown to the reviewer, never fetched. Keep ordinary public
  # post identifiers, but reject ambiguous links and signed download URLs.
  defp public_link(value) when is_binary(value) and byte_size(value) <= 2048 do
    with {:ok, %URI{userinfo: nil, host: host} = uri} when is_binary(host) <- URI.new(value),
         true <- {uri.scheme, uri.port} in [{"http", 80}, {"https", 443}],
         true <- public_host?(String.downcase(host)),
         true <- public_query?(uri.query),
         true <- is_nil(uri.fragment) or Regex.match?(~r/\A[\w-]+\z/, uri.fragment) do
      URI.to_string(%{uri | scheme: "https", port: 443})
    else
      _ -> nil
    end
  end

  defp public_link(_), do: nil

  defp public_host?(host) do
    Regex.match?(~r/\A(?:[a-z0-9][a-z0-9-]*\.)+[a-z][a-z0-9-]*\z/, host) and
      not String.ends_with?(host, [".localhost", ".local", ".internal", ".home.arpa"])
  end

  defp public_query?(nil), do: true

  defp public_query?(query) do
    query
    |> String.split("&")
    |> Enum.all?(
      &Regex.match?(~r/\A(?:id|illust_id|mode|page|p|pid|post|s|v|format|name)=[\w.-]+\z/, &1)
    )
  end
end
