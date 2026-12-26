defmodule Philomena.Archive.DeveloperKeysTest do
  use Philomena.DataCase, async: false

  import Philomena.AttributionFixtures
  import Philomena.UsersFixtures

  alias Philomena.Archive.{DeveloperKeys, Grants}
  alias Philomena.Archive.DeveloperKeys.Key

  setup do
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)
    grant(42)
    %{actor: workspace_actor(confirmed_user_fixture())}
  end

  test "a new key replaces only its owner's digest and is never returned on later reads", %{
    actor: actor
  } do
    other = workspace_actor(confirmed_user_fixture())
    assert {:ok, nil} = DeveloperKeys.load_key(actor)
    assert {:ok, first} = DeveloperKeys.create_key(actor)
    assert {:ok, second} = DeveloperKeys.create_key(other)
    stored = Repo.get!(Key, actor.user.id)
    assert stored.digest == :crypto.hash(:sha256, first)
    assert stored.subject == actor.workspace_subject
    assert stored.origin == Application.fetch_env!(:philomena, :archive_origin)
    assert stored.version == 42
    assert {:ok, stored.issued_at} == DeveloperKeys.load_key(actor)
    assert {:ok, replacement} = DeveloperKeys.create_key(actor)
    refute first == replacement
    assert :error = DeveloperKeys.authenticate(first)
    assert {:ok, owner, 42} = DeveloperKeys.authenticate(replacement)
    assert owner.id == actor.user.id
    assert :ok = DeveloperKeys.delete_key(actor)
    assert :error = DeveloperKeys.authenticate(replacement)
    assert {:ok, nil} = DeveloperKeys.load_key(actor)
    assert {:ok, remaining, 42} = DeveloperKeys.authenticate(second)
    assert remaining.id == other.user.id
  end

  test "a reappointment, outage or revocation cannot reuse the original key", %{actor: actor} do
    assert {:ok, token} = DeveloperKeys.create_key(actor)
    Req.Test.stub(Grants, &Plug.Conn.send_resp(&1, 503, ""))
    assert :error = DeveloperKeys.authenticate(token)
    assert {:error, :unauthorized} = DeveloperKeys.create_key(actor)
    grant(0)
    assert :error = DeveloperKeys.authenticate(token)
    assert {:error, :unauthorized} = DeveloperKeys.load_key(actor)
    assert {:error, :unauthorized} = DeveloperKeys.delete_key(actor)
    grant(43)
    assert :error = DeveloperKeys.authenticate(token)
    assert {:ok, nil} = DeveloperKeys.load_key(actor)
    assert {:ok, new_token} = DeveloperKeys.create_key(actor)
    assert {:ok, _, 43} = DeveloperKeys.authenticate(new_token)
    Application.put_env(:philomena, :art_access, false)
    assert :error = DeveloperKeys.authenticate(new_token)
  end

  test "copying the database to another site does not transfer key access", %{actor: actor} do
    assert {:ok, token} = DeveloperKeys.create_key(actor)
    origin = Application.fetch_env!(:philomena, :archive_origin)
    on_exit(fn -> Application.put_env(:philomena, :archive_origin, origin) end)
    Application.put_env(:philomena, :archive_origin, "https://other.example.test")
    Req.Test.stub(Grants, fn _ -> flunk("key belongs to another site") end)
    assert :error = DeveloperKeys.authenticate(token)
  end

  test "invalid keys and a locked, deleted or rebound account fail before contacting Janny", %{
    actor: actor
  } do
    assert {:ok, token} = DeveloperKeys.create_key(actor)
    Req.Test.stub(Grants, fn _ -> flunk("no eligible local key") end)

    for invalid <- [nil, "", token <> " ", actor.user.authentication_token] do
      assert :error = DeveloperKeys.authenticate(invalid)
    end

    now = DateTime.utc_now(:second)

    for attrs <- [
          [locked_at: now],
          [deleted_at: now],
          [confirmed_at: nil],
          [google_subject: "other"]
        ] do
      user = actor.user |> change(attrs) |> Repo.update!()
      assert :error = DeveloperKeys.authenticate(token)
      user |> change(Map.take(actor.user, Keyword.keys(attrs))) |> Repo.update!()
    end
  end

  test "browser management requires the active, unbanned Workspace identity", %{actor: actor} do
    Req.Test.stub(Grants, fn _ -> flunk("no authenticated Workspace actor") end)

    for denied <- [
          actor(),
          actor(actor.user),
          %{actor | workspace_subject: "other"},
          %{actor | ban: %{}}
        ] do
      assert {:error, :unauthorized} = DeveloperKeys.create_key(denied)
      assert {:error, :unauthorized} = DeveloperKeys.delete_key(denied)
      assert {:error, :unauthorized} = DeveloperKeys.load_key(denied)
    end
  end

  test "simultaneous replacements leave only one usable key", %{actor: actor} do
    tasks =
      for _ <- 1..2 do
        Task.async(fn ->
          receive do
            :go -> DeveloperKeys.create_key(actor)
          end
        end)
      end

    Enum.each(tasks, &send(&1.pid, :go))

    keys =
      Enum.map(tasks, fn task ->
        {:ok, key} = Task.await(task)
        key
      end)

    assert Repo.aggregate(Key, :count) == 1
    assert Enum.count(keys, &match?({:ok, _, 42}, DeveloperKeys.authenticate(&1))) == 1
  end

  defp grant(version) do
    Req.Test.stub(Grants, fn conn ->
      assert conn.request_path == "/internal/fairbooru/v2/developers/resolve"
      grants = if version > 0, do: ["view_private"], else: []
      Req.Test.json(conn, %{active: version > 0, version: version, grants: grants})
    end)
  end
end
