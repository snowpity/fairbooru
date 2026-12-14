defmodule Philomena.Archive.ArtLeadGrantsTest do
  use ExUnit.Case, async: false

  alias Philomena.Archive.{Grants, Janny}
  alias Philomena.Attribution.Actor
  alias Philomena.Users.User

  @subject "fictional-google-sub"
  @actions ~w(view_private create_asset edit_tags publish_asset delete_asset)a
  @lead %{user_id: 7, kind: :workspace, subject: @subject, grants: @actions}
  @confirmed ~U[2026-01-01 00:00:00Z]

  setup do
    for {key, enabled} <- [art_access: false, art_leads: true] do
      previous = Application.fetch_env(:philomena, key)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:philomena, key, value)
          :error -> Application.delete_env(:philomena, key)
        end
      end)

      Application.put_env(:philomena, key, enabled)
    end

    refute Janny.enabled?()
    Req.Test.stub(Grants, fn conn -> flunk("Unexpected request to #{conn.request_path}") end)

    user = %User{id: 7, confirmed_at: @confirmed, google_subject: @subject}
    actor = %Actor{ip: nil, user: user, workspace_subject: @subject, archive_access: @lead}
    %{actor: actor}
  end

  test "a matching Workspace decision grants all five actions without HTTP", %{actor: actor} do
    assert MapSet.new(Grants.for_operation(actor)) == MapSet.new(@actions)

    for action <- @actions do
      assert Grants.allowed?(actor, action)
    end
  end

  test "an absent or mismatched decision denies access without falling back to v1", %{
    actor: actor
  } do
    assert Grants.allowed?(actor, :view_private)

    for decision <- [
          nil,
          %{@lead | grants: []},
          %{@lead | user_id: 8},
          %{@lead | subject: String.upcase(@subject)},
          %{@lead | kind: :volunteer}
        ] do
      assert Grants.for_operation(%{actor | archive_access: decision}) == []
    end

    admin = %{actor | archive_access: nil, user: %{actor.user | role: "admin"}}
    refute Grants.allowed?(admin, :view_private)
  end

  test "mismatched, ineligible and volunteer identities never reach either resolver", %{
    actor: %{user: user} = actor
  } do
    volunteer = %{
      user_id: user.id,
      kind: :volunteer,
      subject: Ecto.UUID.generate(),
      grants: @actions
    }

    for ineligible <- [
          %Actor{ip: nil},
          %{actor | workspace_subject: nil},
          %{actor | workspace_subject: String.upcase(@subject)},
          %{actor | ban: %{}},
          %{actor | user: %{user | confirmed_at: nil}},
          %{actor | user: %{user | locked_at: @confirmed}},
          %{actor | user: %{user | deleted_at: @confirmed}},
          %{actor | user: %{user | google_subject: nil}},
          %Actor{ip: nil, user: %{user | google_subject: nil}, archive_access: volunteer}
        ] do
      assert Grants.for_operation(ineligible) == []
    end
  end
end
