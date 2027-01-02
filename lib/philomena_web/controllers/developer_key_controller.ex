defmodule PhilomenaWeb.DeveloperKeyController do
  use PhilomenaWeb, :controller

  alias Philomena.Archive.DeveloperKeys
  alias PhilomenaWeb.{ArchiveAccessPage, ArchivePaths}

  plug :require_workspace

  def show(conn, _params) do
    case DeveloperKeys.load_key(conn.assigns.actor) do
      {:ok, issued_at} -> page(conn, issued_at, nil)
      {:error, :unauthorized} -> denied(conn)
    end
  end

  def create(conn, _params) do
    case DeveloperKeys.create_key(conn.assigns.actor) do
      {:ok, token} -> page(conn, nil, token)
      {:error, :unauthorized} -> denied(conn)
    end
  end

  def delete(conn, _params) do
    case DeveloperKeys.delete_key(conn.assigns.actor) do
      :ok ->
        conn
        |> put_flash(:info, "Your developer API key has been revoked.")
        |> redirect(to: ArchivePaths.path(conn, "/account/developer"))

      {:error, :unauthorized} ->
        denied(conn)
    end
  end

  defp require_workspace(%{assigns: %{workspace_authenticated?: true}} = conn, _opts), do: conn
  defp require_workspace(conn, _opts), do: conn |> denied() |> halt()

  defp denied(conn), do: ArchiveAccessPage.respond(conn, 403, "Developer access required.")

  defp page(conn, issued_at, token) do
    render(conn, "show.html",
      page_title: "Developer portal",
      issued_at: issued_at,
      token: token,
      path: ArchivePaths.path(conn, "/account/developer"),
      layout: {PhilomenaWeb.LayoutView, "archive.html"}
    )
  end
end
