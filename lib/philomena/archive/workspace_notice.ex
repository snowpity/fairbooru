defmodule Philomena.Archive.WorkspaceNotice do
  @moduledoc """
  Sends a courtesy message for access that Janny has already granted.
  A failed or missed notice never changes access or creates a local account.
  """

  alias Philomena.Archive.Janny
  alias Philomena.Mailer

  @permissions %{
    view_private: "View private artwork",
    create_asset: "Upload artwork",
    edit_tags: "Edit tags",
    publish_asset: "Publish artwork or make it private",
    delete_asset: "Delete and restore artwork"
  }

  @spec process() :: :ok | :empty | :error
  def process do
    with {:ok, notice} <- Janny.claim_workspace_notice() do
      case Mailer.deliver(message(notice)) do
        {:ok, _} -> :ok
        _ -> :error
      end
    end
  catch
    # Relay errors can include recipient details. Never log or retry a claim.
    _, _ -> :error
  end

  defp message(%{email: email, grants: grants}) do
    origin = Application.fetch_env!(:philomena, :archive_origin)
    prefix = if origin == "https://dev.fairbooru.org", do: "[Development] ", else: ""
    url = origin <> Application.get_env(:philomena, :fairbooru_base_path, "") <> "/sessions/new"
    permissions = Enum.map_join(grants, "\n", &("- " <> Map.fetch!(@permissions, &1)))

    body = """
    Your Fairbooru access is ready!

    Open #{url} and choose “Sign in with Google Workspace”.
    Use the organization account that received this email.

    Your permissions
    #{permissions}

    If you have questions about your access, contact your Art lead.
    """

    Swoosh.Email.new(
      to: {email, email},
      subject: prefix <> "Your Fairbooru access",
      text_body: body
    )
    |> Mailer.format_message()
  end
end
