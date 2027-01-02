defmodule Philomena.Archive.WorkspaceNoticeTest do
  use ExUnit.Case, async: false
  use Patch

  import Plug.Conn

  alias Philomena.Archive.{Grants, WorkspaceNotice}
  alias Philomena.Volunteers
  alias Philomena.Volunteers.Poller

  @path "/internal/fairbooru/v2/workspace-notices/claim"
  @notice %{email: "staff.artist@marefair.org", grants: ["edit_tags"]}

  setup do
    for {key, value} <- [art_access: true, archive_origin: "https://dev.fairbooru.org"] do
      previous = Application.fetch_env(:philomena, key)

      on_exit(fn ->
        case previous do
          {:ok, old} -> Application.put_env(:philomena, key, old)
          :error -> Application.delete_env(:philomena, key)
        end
      end)

      Application.put_env(:philomena, key, value)
    end

    :ok
  end

  test "one development notice lists just the selected permission and links to Google sign-in" do
    stub(@notice)
    assert :ok = WorkspaceNotice.process()
    assert_claimed_once()

    assert_received {:email,
                     %{
                       subject: "[Development] Your Fairbooru access",
                       text_body: body,
                       to: [{_, "staff.artist@marefair.org"}]
                     }}

    assert body =~ "https://dev.fairbooru.org/sessions/new"
    assert body =~ "Sign in with Google Workspace"
    assert body =~ "- Edit tags"

    refute String.contains?(body, [
             "Upload",
             "View private",
             "Publish",
             "Delete",
             "password",
             "invitations",
             "#",
             "?"
           ])

    refute_received {:email, _}
  end

  test "a production notice uses the production sign-in page and human-readable permissions" do
    Application.put_env(:philomena, :archive_origin, "https://fairbooru.org")

    stub(%{
      email: "staff@snowpity.org",
      grants: ~w(view_private create_asset publish_asset delete_asset)
    })

    assert :ok = WorkspaceNotice.process()
    assert_claimed_once()

    assert_received {:email,
                     %{
                       subject: "Your Fairbooru access",
                       text_body: body,
                       to: [{_, "staff@snowpity.org"}]
                     }}

    assert body =~ "https://fairbooru.org/sessions/new"
    assert body =~ "- View private artwork"
    assert body =~ "- Upload artwork"
    assert body =~ "- Publish artwork or make it private"
    assert body =~ "- Delete and restore artwork"
    refute body =~ "Edit tags"
  end

  test "no mail for idle, disabled or unavailable access" do
    stub(204)
    assert :empty = WorkspaceNotice.process()
    assert_claimed_once()
    stub(503)
    assert :error = WorkspaceNotice.process()
    assert_claimed_once()
    Application.put_env(:philomena, :art_access, false)
    stub(@notice)
    assert :empty = WorkspaceNotice.process()
    refute_received {:request, _, _, _}
    refute_received {:email, _}
  end

  test "only canonical Workspace addresses and exact nonempty grants are accepted" do
    for invalid <- [
          %{email: @notice.email},
          Map.put(@notice, :extra, true),
          %{@notice | grants: "edit_tags"},
          %{@notice | grants: []},
          %{@notice | grants: ["edit_tags", "edit_tags"]},
          %{@notice | grants: ["edit_tags", "manage_access"]},
          %{@notice | email: nil},
          %{@notice | email: "staff@example.org"},
          %{@notice | email: "staff@snowpity.org.example.org"},
          %{@notice | email: "Staff@marefair.org"},
          %{@notice | email: "staff+alias@marefair.org"},
          %{@notice | email: "staff@snowpity.org\r\nBcc: staff@marefair.org"},
          %{@notice | email: String.duplicate("a", 65) <> "@snowpity.org"}
        ] do
      stub(invalid)
      assert :error = WorkspaceNotice.process()
      assert_claimed_once()
      refute_received {:email, _}
    end
  end

  test "a relay exception does not leak the recipient, retry or report the notice" do
    stub(@notice)
    patch(Swoosh.Adapters.Test, :deliver, fn _, _ -> raise @notice.email end)

    output = ExUnit.CaptureLog.capture_log(fn -> assert :error = WorkspaceNotice.process() end)
    refute output =~ @notice.email
    assert_claimed_once()
    refute_received {:email, _}
  end

  test "slow notices run outside the ordinary invitation poll" do
    owner = self()

    patch(WorkspaceNotice, :process, fn ->
      send(owner, {:started, self()})

      receive do
        :finish -> :ok
      after
        3_000 -> :error
      end
    end)

    patch(Volunteers, :process_invitation, fn ->
      send(owner, :invitation)
      :empty
    end)

    assert {:noreply, nil} = Poller.handle_info(:workspace_notice, nil)
    assert_receive {:started, task}, 1_000
    refute task == self()
    ref = Process.monitor(task)
    assert {:noreply, nil} = Poller.handle_info(:poll, nil)
    assert_received :invitation
    send(task, :finish)
    assert_receive {:DOWN, ^ref, :process, ^task, :normal}, 1_000
    refute_received {:started, _}
  end

  defp stub(response) do
    owner = self()

    Req.Test.stub(Grants, fn conn ->
      {:ok, body, conn} = read_body(conn)
      send(owner, {:request, conn.method, conn.request_path, JSON.decode!(body)})

      if is_integer(response),
        do: send_resp(conn, response, ""),
        else: Req.Test.json(conn, response)
    end)
  end

  defp assert_claimed_once do
    assert_received {:request, "POST", @path, body}
    assert body == %{}
    refute_received {:request, _, _, _}
  end
end
