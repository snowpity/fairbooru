defmodule PhilomenaWeb.ArchivePaths do
  @moduledoc false

  def prefix(%Plug.Conn{script_name: [_ | _] = script_name}),
    do: "/" <> Enum.join(script_name, "/")

  def prefix(%Plug.Conn{}), do: base_path()
  def prefix(_conn), do: base_path()

  # Only return to known, read-only archive screens. Never store or replay a
  # submitted URL, query string, OAuth callback, token or mutation.
  @destinations %{
    "account" => "/account",
    "developer" => "/account/developer",
    "upload" => "/images/new",
    "import" => "/images/new?from=booru",
    "actions" => "/archive/actions"
  }

  def destination("image-" <> id) do
    if Regex.match?(~r/\A[1-9][0-9]{0,9}\z/, id), do: "/images/" <> id
  end

  def destination(key), do: Map.get(@destinations, key)

  def valid_next(key), do: if(destination(key), do: key)

  def sign_in(conn, key) do
    suffix = if valid_next(key), do: "?next=" <> key, else: ""
    path(conn, "/sessions/new" <> suffix)
  end

  def path(conn, "/" <> _ = path) do
    prefix = prefix(conn)

    if prefix == "" or path == prefix or String.starts_with?(path, prefix <> "/") or
         String.starts_with?(path, prefix <> "?") do
      path
    else
      prefix <> path
    end
  end

  def cookie_path(conn) do
    case prefix(conn) do
      "" -> "/"
      prefix -> prefix
    end
  end

  def strip_prefix(conn, path) when is_binary(path) do
    case prefix(conn) do
      "" ->
        {:ok, path}

      prefix when path == prefix ->
        {:ok, "/"}

      prefix ->
        if String.starts_with?(path, prefix <> "/") do
          {:ok, String.replace_prefix(path, prefix, "")}
        else
          {:error, :outside_base_path}
        end
    end
  end

  defp base_path, do: Application.get_env(:philomena, :fairbooru_base_path, "")
end
