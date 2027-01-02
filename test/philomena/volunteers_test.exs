defmodule Philomena.VolunteersTest do
  use Philomena.DataCase, async: false
  use Patch

  import Philomena.UsersFixtures
  import Plug.Conn

  alias Philomena.Archive.Grants
  alias Philomena.Users.User
  alias Philomena.Volunteers.{Account, ResetWorker}
  alias Philomena.{Users, Volunteers}

  @origin "https://dev.fairbooru.org"
  @password "volunteer password one"
  @replacement "volunteer password two"

  setup do
    previous = Application.fetch_env(:philomena, :art_access)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:philomena, :art_access, value)
        :error -> Application.delete_env(:philomena, :art_access)
      end
    end)

    Application.put_env(:philomena, :art_access, true)
    identity = %{subject: Ecto.UUID.generate(), email: unique_user_email(), version: 1}
    stub(identity)
    %{identity: identity}
  end

  test "disabling Art access stops both mailbox claims and queued recovery", %{identity: identity} do
    register(identity)
    queued = request_reset(identity.email)
    Application.put_env(:philomena, :art_access, false)
    Req.Test.stub(Grants, fn _ -> flunk("disabled worker called Janny") end)
    assert :empty = Volunteers.process_invitation()
    assert :ok = ResetWorker.perform(queued)
    assert :error = Volunteers.authenticate(identity.email, @password)
    refute_received {:email, _}
  end

  test "mailbox has no work or refuses an invalid recipient", %{identity: identity} do
    Req.Test.stub(Grants, &send_resp(&1, 204, ""))
    assert :empty = Volunteers.process_invitation()
    stub(%{identity | email: "not an address"})
    assert :error = Volunteers.process_invitation()
    assert_received {:reported, "failed"}
    refute Repo.get(Account, identity.subject)
    refute_received {:email, _}
  end

  test "delayed delivery respects the original UTC deadline, including subsecond timestamps", %{
    identity: identity
  } do
    deadline = DateTime.add(DateTime.utc_now(:second), 600)
    stamp = String.replace_suffix(DateTime.to_iso8601(deadline), "Z", ".1234567Z")
    stub(identity, expires_at: stamp)
    assert :ok = Volunteers.process_invitation()
    assert Repo.get!(Account, identity.subject).invitation_expires_at == deadline
    assert_received {:email, %{text_body: body}}
    assert body =~ Calendar.strftime(deadline, "%Y-%m-%d %H:%M:%S UTC")
    refute body =~ "72 hours"
  end

  test "a missing, invalid, expired or overlong deadline cannot create an invitation", %{
    identity: identity
  } do
    now = DateTime.utc_now(:second)

    for expiry <- [nil, 0, "unknown", DateTime.add(now, -1), DateTime.add(now, 73, :hour)] do
      stub(identity, expires_at: expiry)
      assert :error = Volunteers.process_invitation()
      refute Repo.get(Account, identity.subject)
      refute_received {:email, _}
    end
  end

  test "queue failures retry the same opaque ID and keep recovery responses generic", %{
    identity: identity
  } do
    register(identity)
    owner = self()

    patch(Exq, :enqueue, fn Exq, "indexing", ResetWorker, [id] ->
      send(owner, {:queued, id})
      raise identity.email
    end)

    output =
      ExUnit.CaptureLog.capture_log(fn ->
        assert :ok = Volunteers.request_reset(identity.email)
        assert :ok = Volunteers.request_reset("nobody@example.org")
      end)

    assert_received {:queued, id}
    assert_received {:queued, ^id}
    assert_received {:queued, unknown}
    assert_received {:queued, ^unknown}
    refute id == unknown
    refute_received {:queued, _}
    assert output =~ "could not be queued"
    refute output =~ identity.email
    refute output =~ id
    refute_received {:email, _}
  end

  test "a relay failure reports no details and lets the next claim issue a fresh link", %{
    identity: identity
  } do
    patch(Swoosh.Adapters.Test, :deliver, fn mail, _ -> raise mail.text_body end)
    assert :error = Volunteers.process_invitation()
    assert_received {:reported, "failed"}
    refute_received {:reported, "sent"}
    previous = Repo.get!(Account, identity.subject).invitation_digest
    restore(Swoosh.Adapters.Test)
    token = invite(identity)
    refute Repo.get!(Account, identity.subject).invitation_digest == previous
    assert {:ok, _} = Volunteers.pending(token)
  end

  test "the invite binds its email exactly once and cannot supply a role or Google ID", %{
    identity: %{email: email, subject: subject} = identity
  } do
    token = invite(identity)
    account = Repo.get!(Account, subject)
    assert is_nil(account.user_id)

    assert account.invitation_digest ==
             :crypto.hash(:sha256, Base.url_decode64!(token, padding: false))

    assert {:ok, ^email} = Volunteers.pending(token)
    assert :error = Volunteers.pending(token <> "=")

    input =
      Map.merge(params(), %{
        "email" => "other@example.org",
        "role" => "admin",
        "google_subject" => "123"
      })

    assert {:ok, user} = Volunteers.accept(token, input)
    assert_received {:reported, "accepted"}
    assert_received {:accepted_as, "Example Artist"}
    assert user.email == email
    assert user.role == "user"
    assert user.confirmed_at
    refute user.google_subject
    assert {:ok, ^subject, 1} = Volunteers.session_identity(user.id)
    assert :error = Volunteers.pending(token)
    assert {:error, :invalid} = Volunteers.accept(token, input)
    refute_received {:reported, "accepted"}

    assert {:ok, authenticated, ^subject, 1} =
             Volunteers.authenticate(String.upcase(email), @password)

    assert authenticated.id == user.id
    assert :error = Volunteers.authenticate(email, @replacement)
  end

  test "an existing Workspace profile stops a password invitation before delivery", %{
    identity: identity
  } do
    for domain <- ["marefair.org", "snowpity.org"] do
      email = "example-staff@" <> domain

      google = %Philomena.Workspace.Identity{
        subject: Ecto.UUID.generate(),
        email: email,
        domain: domain,
        expires_at: System.system_time(:second) + 600
      }

      assert {:ok, user} = Users.fetch_or_register_workspace_user(google)
      claim = %{identity | email: email, subject: Ecto.UUID.generate()}
      stub(claim)
      assert :error = Volunteers.process_invitation()
      assert_received {:reported, "failed"}
      refute_received {:email, _}
      refute Repo.get(Account, claim.subject)
      assert Repo.get!(User, user.id).google_subject == google.subject
    end
  end

  test "an existing email never gains a password, binding or account lock", %{identity: identity} do
    user = confirmed_user_fixture(email: String.upcase(identity.email))
    assert :error = Volunteers.process_invitation()
    assert_received {:reported, "failed"}
    refute Repo.get(Account, identity.subject)
    assert :error = Volunteers.authenticate(identity.email, valid_user_password())
    assert :error = Volunteers.session_identity(user.id)
    assert :ok = ResetWorker.perform(request_reset(identity.email))
    refute_received {:email, _}
    assert Repo.get!(User, user.id).failed_attempts == user.failed_attempts
  end

  test "validation errors and remote rejection preserve a retryable invitation", %{
    identity: identity
  } do
    token = invite(identity)

    for name <- [" ", "a\0b", "a\u0085b", String.duplicate("🦊", 26)] do
      assert {:error, :invalid_name} = Volunteers.accept(token, %{params() | "name" => name})
    end

    for invalid <- [
          params("short"),
          params("long but\0truncated"),
          params(String.duplicate("å", 37))
        ] do
      assert {:error, :invalid_password} = Volunteers.accept(token, invalid)
    end

    for invalid <- [
          Map.delete(params(), "password_confirmation"),
          %{params() | "password_confirmation" => "mismatch"}
        ] do
      assert {:error, :password_mismatch} = Volunteers.accept(token, invalid)
    end

    confirmed_user_fixture(name: "Example Artist")
    assert {:error, :invalid_name} = Volunteers.accept(token, params())
    refute_received {:reported, "accepted"}
    valid = %{params() | "name" => "Different Artist"}

    for {status, expected} <- [{409, :stale}, {503, :unavailable}] do
      stub(identity, accepted: status)
      assert {:error, ^expected} = Volunteers.accept(token, valid)
      assert is_nil(Repo.get!(Account, identity.subject).user_id)
      refute Users.get_user_by_email(identity.email)
    end

    stub(identity)
    assert {:ok, _} = Volunteers.accept(token, valid)
  end

  test "a breached password leaves both kinds of link usable", %{identity: identity} do
    patch(Users, :password_compromised?, fn value -> value == @replacement end)
    token = invite(identity)
    assert {:error, :compromised_password} = Volunteers.accept(token, params(@replacement))
    assert {:ok, _} = Volunteers.accept(token, params())

    reset = issue_reset(identity)
    assert {:error, :compromised_password} = Volunteers.reset(reset, params(@replacement))
    assert {:ok, _} = Volunteers.reset(reset, params("another unique password"))
  end

  test "password authentication preserves a required second factor for the challenge", %{
    identity: identity
  } do
    user = register(identity)
    user |> change(otp_required_for_login: true) |> Repo.update!()

    assert {:ok, %{otp_required_for_login: true}, _, _} =
             Volunteers.authenticate(identity.email, @password)

    assert {:ok, _, _} = Volunteers.session_identity(user.id)
  end

  test "recovery retries a transient delivery failure without exposing message content", %{
    identity: identity
  } do
    register(identity)
    job = request_reset(identity.email)
    patch(Swoosh.Adapters.Test, :deliver, fn mail, _ -> raise mail.text_body end)

    assert_raise RuntimeError, "Volunteer recovery delivery failed.", fn ->
      ResetWorker.perform(job)
    end

    restore(Swoosh.Adapters.Test)
    assert :ok = ResetWorker.perform(job)
    token = mail_token(identity.email, "/password/reset")

    assert {:ok, _} =
             Volunteers.reset(token, %{
               password: @replacement,
               password_confirmation: @replacement
             })
  end

  test "resend and expiry invalidate previous links", %{identity: identity} do
    first = invite(identity)
    next = %{identity | version: 2}
    stub(next)
    second = invite(next)
    assert :error = Volunteers.pending(first)
    assert {:error, :invalid} = Volunteers.accept(first, params())
    assert {:ok, _} = Volunteers.pending(second)
    expire(identity, :invitation_expires_at)
    assert :error = Volunteers.pending(second)
    assert {:error, :invalid} = Volunteers.accept(second, params())
    refute_received {:reported, "accepted"}
  end

  test "recovery requests and links expire after 30 minutes", %{identity: identity} do
    register(identity)
    queued = request_reset(identity.email)
    past = DateTime.add(DateTime.utc_now(:second), -31, :minute)
    Repo.get!(Account, identity.subject) |> change(reset_requested_at: past) |> Repo.update!()
    assert :ok = ResetWorker.perform(queued)
    refute_received {:email, _}

    now = DateTime.utc_now(:second)
    token = issue_reset(identity)
    account = Repo.get!(Account, identity.subject)
    assert DateTime.diff(account.reset_expires_at, now) in 1800..1805
    expire(identity, :reset_expires_at)
    assert :error = Volunteers.reset(token, params())
  end

  test "a revoked volunteer can be invited back only as the same subject and user", %{
    identity: identity
  } do
    user = register(identity)
    session = Users.generate_volunteer_session_token(user)
    reset = issue_reset(identity)
    pending_job = request_reset(identity.email)
    assert :error = Volunteers.process_invitation()
    refute_received {:email, _}

    stub(%{identity | subject: Ecto.UUID.generate()})
    assert :error = Volunteers.process_invitation()
    stub(%{identity | email: unique_user_email(), version: 2})
    assert :error = Volunteers.process_invitation()
    refute_received {:email, _}

    next = %{identity | version: 2}
    stub(next)
    token = invite(next)
    refute Users.get_volunteer_session_user(session)
    assert :error = Volunteers.session_identity(user.id)
    assert :error = Volunteers.authenticate(identity.email, @password)
    assert :error = Volunteers.reset(reset, params(@replacement))
    assert :ok = ResetWorker.perform(pending_job)
    refute_received {:email, _}
    assert {:ok, reactivated} = Volunteers.accept(token, params(@replacement))
    assert user.id == reactivated.id
    assert :error = Volunteers.authenticate(identity.email, @password)
    assert {:ok, _, _, 2} = Volunteers.authenticate(identity.email, @replacement)
  end

  test "recovery queues only an opaque ID, binds the email and revokes every session", %{
    identity: identity
  } do
    user = register(identity)
    session = Users.generate_volunteer_session_token(user)
    stale = request_reset(identity.email)
    latest = request_reset(identity.email)
    assert :ok = ResetWorker.perform(stale)
    refute_received {:email, _}
    assert :ok = ResetWorker.perform(latest)
    token = mail_token(identity.email, "/password/reset")
    assert :ok = ResetWorker.perform(latest)
    refute_received {:email, _}
    assert :error = Volunteers.pending(token)
    assert {:error, :invalid_password} = Volunteers.reset(token, params("short"))
    assert {:ok, updated} = Volunteers.reset(token, params(@replacement))
    assert updated.id == user.id
    refute Users.get_volunteer_session_user(session)
    refute Users.generate_volunteer_session_token(user)
    assert :error = Volunteers.reset(token, params())
    assert :error = Volunteers.authenticate(identity.email, @password)
    assert {:ok, _, _, 1} = Volunteers.authenticate(identity.email, @replacement)
  end

  test "disabled, stale or unavailable Janny accounts cannot authenticate or reset", %{
    identity: identity
  } do
    register(identity)
    token = issue_reset(identity)

    for opts <- [[active: false], [version: 2], [offline: true]] do
      stub(identity, opts)
      assert :error = Volunteers.authenticate(identity.email, @password)
      assert :error = Volunteers.reset(token, params(@replacement))
    end

    stub(identity)
    expire(identity, :reset_expires_at)
    assert :error = Volunteers.reset(token, params(@replacement))
    assert {:ok, _, _, 1} = Volunteers.authenticate(identity.email, @password)
  end

  test "local suspension blocks existing credentials even when Janny approves", %{
    identity: identity
  } do
    user = register(identity)
    token = issue_reset(identity)
    user |> User.lock_changeset() |> Repo.update!()
    assert :error = Volunteers.session_identity(user.id)
    assert :error = Volunteers.authenticate(identity.email, @password)
    assert :error = Volunteers.reset(token, params(@replacement))
    assert :ok = ResetWorker.perform(request_reset(identity.email))
    refute_received {:email, _}
    assert Repo.get!(User, user.id).locked_at
  end

  defp stub(identity, opts \\ []) do
    owner = self()

    Req.Test.stub(Grants, fn conn ->
      assert conn.method == "POST"
      {:ok, body, conn} = read_body(conn)
      payload = JSON.decode!(body)

      case conn.request_path do
        "/internal/fairbooru/v2/invitations/claim" ->
          assert payload == %{"includeExpiry" => true}

          expiry =
            Keyword.get(opts, :expires_at, DateTime.add(DateTime.utc_now(:second), 72, :hour))

          Req.Test.json(conn, Map.put(identity, :expiresAt, expiry))

        "/internal/fairbooru/v2/invitations/report" ->
          status = payload["status"]

          expected = %{
            "status" => status,
            "subject" => identity.subject,
            "version" => identity.version
          }

          if status == "accepted" do
            assert is_binary(payload["displayName"])
            assert payload == Map.put(expected, "displayName", payload["displayName"])
            send(owner, {:accepted_as, payload["displayName"]})
          else
            assert payload == expected
          end

          send(owner, {:reported, status})
          code = if status == "accepted", do: Keyword.get(opts, :accepted, 204), else: 204
          send_resp(conn, code, "")

        "/internal/fairbooru/v2/grants/resolve" ->
          assert payload == %{"issuer" => @origin, "subject" => identity.subject}

          if opts[:offline] do
            send_resp(conn, 503, "")
          else
            Req.Test.json(conn, %{
              active: Keyword.get(opts, :active, true),
              version: Keyword.get(opts, :version, identity.version),
              grants: []
            })
          end
      end
    end)
  end

  defp register(identity) do
    token = invite(identity)
    assert {:ok, user} = Volunteers.accept(token, params())
    user
  end

  defp params(password \\ @password) do
    %{"name" => "Example Artist", "password" => password, "password_confirmation" => password}
  end

  defp invite(identity) do
    assert :ok = Volunteers.process_invitation()
    assert_received {:reported, "sent"}
    mail_token(identity.email, "/invitations/accept")
  end

  defp request_reset(email) do
    assert :ok = Volunteers.request_reset(email)
    refute_received {:email, _}

    assert %{queue: "indexing", class: "Philomena.Volunteers.ResetWorker", args: [id]} =
             List.last(Exq.Mock.jobs())

    assert {:ok, ^id} = Ecto.UUID.cast(id)
    id
  end

  defp issue_reset(identity) do
    assert :ok = ResetWorker.perform(request_reset(identity.email))
    mail_token(identity.email, "/password/reset")
  end

  defp mail_token(email, path) do
    assert_received {:email, %{to: [{_, ^email}], subject: subject, text_body: body}}
    assert String.starts_with?(subject, "[Development] ")
    assert body =~ "[Development]"
    assert body =~ if(path == "/password/reset", do: "30 minutes", else: "UTC")
    [_, token] = Regex.run(~r/#([A-Za-z0-9_-]{43})\n/, body)
    assert body =~ @origin <> path <> "#" <> token
    token
  end

  defp expire(identity, field) do
    past = DateTime.add(DateTime.utc_now(:second), -1, :hour)
    Repo.get!(Account, identity.subject) |> change([{field, past}]) |> Repo.update!()
  end
end
