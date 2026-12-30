defmodule PhilomenaWeb.ArchiveAccessPage do
  @moduledoc """
  Recovery pages for archive website requests. API and media routes keep their
  own responses. A wildcard Accept is not a request for an HTML document.
  """
  import Plug.Conn
  import Phoenix.Controller

  alias PhilomenaWeb.{ArchivePaths, ArchiveView, LayoutView}

  def html?(conn) do
    conn
    |> get_req_header("accept")
    |> Enum.flat_map(&Plug.Conn.Utils.list/1)
    |> Enum.any?(fn type ->
      case Plug.Conn.Utils.media_type(type) do
        {:ok, "text", "html", params} -> not Regex.match?(~r/^0(?:\.0+)?$/, params["q"] || "1")
        _ -> false
      end
    end)
  end

  def respond(conn, status, fallback, reason \\ :access) do
    if html?(conn) do
      next = next_page(conn)
      signed_in = conn.assigns[:archive_authenticated?] == true
      {title, message, action} = guidance(reason, signed_in, next, fallback)

      # Don't reflect arbitrary search, form or OAuth parameters in the layout.
      %{conn | params: %{}}
      |> put_status(status)
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_view(ArchiveView)
      |> render("access.html",
        page_title: title,
        message: message,
        action: action,
        next: next,
        layout: {LayoutView, "archive.html"}
      )
    else
      conn |> put_status(status) |> text(fallback)
    end
  end

  defp next_page(%{path_info: ["account", "developer"]}), do: "developer"
  defp next_page(%{path_info: [path]}) when path in ["account", "profile"], do: "account"
  defp next_page(%{path_info: ["archive", "actions"]}), do: "actions"
  defp next_page(%{path_info: ["images", "new"], params: %{"from" => "booru"}}), do: "import"
  defp next_page(%{path_info: ["images", "import" | _]}), do: "import"
  defp next_page(%{path_info: ["images", "new"]}), do: "upload"
  defp next_page(%{path_info: ["images"], method: "POST"}), do: "upload"
  defp next_page(%{path_info: ["images", id | _]}), do: ArchivePaths.valid_next("image-" <> id)
  defp next_page(%{path_info: [id]}), do: ArchivePaths.valid_next("image-" <> id)

  defp next_page(%{path_info: ["auth", "google" | _]} = conn),
    do: conn.assigns[:archive_next]

  defp next_page(_), do: nil

  defp guidance(:missing, signed_in, _, _) do
    message =
      if signed_in,
        do: "Check the link with the person who shared it. If you need access, ask an Art lead.",
        else: "Check the link or sign in with the account you use for Fairbooru."

    {"Page unavailable", message, if(signed_in, do: :browse, else: :login)}
  end

  defp guidance(:workspace, _, _, _),
    do:
      {"We couldn’t sign you in",
       "Try your Snowpity or Mare Fair Google account. If you still can’t get in, ask a Janny Tools administrator to check your Art or developer access.",
       :retry}

  defp guidance(:offline, _, _, _),
    do:
      {"Workspace sign-in is unavailable",
       "Try again in a few minutes. You can still browse published images.", :retry}

  defp guidance(:limited, _, _, _),
    do:
      {"Please wait before trying again",
       "There have been too many requests. Give it a few minutes and try again.", :browse}

  defp guidance(:search, _, _, _),
    do:
      {"Check your search",
       "Try a simpler search with tags separated by commas, or start again from the first page.",
       :browse}

  defp guidance(:invalid, _, _, message), do: {"Check your submission", message, :browse}

  defp guidance(:access, false, "developer", _),
    do:
      {"Sign in to manage your API key",
       "Use the Google Workspace account that has developer access in Janny Tools. After sign-in, you’ll return to the API key page.",
       :login}

  defp guidance(:access, true, "developer", _),
    do:
      {"Developer access required",
       "Ask a Janny Tools administrator for developer access. If you already have access, sign in with the Google account they approved.",
       :switch}

  defp guidance(:access, false, _, _),
    do:
      {"Sign in to continue",
       "Use your Fairbooru account to open this page. Public artwork is available without signing in.",
       :login}

  defp guidance(:access, true, _, _),
    do:
      {"Access required",
       "You’re signed in, but this account can’t perform that action. Ask an Art lead to check your permissions.",
       :account}
end
