defmodule PhilomenaMedia.ObjectKey do
  @moduledoc """
  Maps logical media keys to physical keys only at the S3 boundary.
  Local storage keeps its original layout. Managed deployments share a
  private bucket and never fall back to unprefixed objects.
  """

  @prefixes ~w(fairbooru-dev fairbooru-prod)

  @spec resolve(String.t()) :: {:ok, String.t()} | :error
  def resolve(key) when is_binary(key) do
    case Application.get_env(:philomena, :s3_object_prefix) do
      nil ->
        {:ok, key}

      prefix when prefix in @prefixes ->
        if Enum.all?(String.split(key, "/"), &valid_segment?/1) do
          {:ok, prefix <> "/" <> key}
        else
          :error
        end

      _ ->
        :error
    end
  end

  def resolve(_key), do: :error

  @spec resolve!(String.t()) :: String.t()
  def resolve!(key) do
    case resolve(key) do
      {:ok, physical_key} -> physical_key
      :error -> raise ArgumentError, "invalid object key or storage prefix"
    end
  end

  # Generated media paths use plain segments. Reject ambiguous paths before
  # any URL encoding, path normalization or bulk-delete XML serialization.
  defp valid_segment?("fairbooru-" <> _), do: false
  defp valid_segment?(segment) when segment in ["", ".", ".."], do: false
  defp valid_segment?(segment), do: Regex.match?(~r/\A[a-zA-Z0-9_.-]+\z/, segment)
end
