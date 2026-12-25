defmodule Philomena.Volunteers do
  @moduledoc """
  Invitation-only local accounts. Janny owns the immutable subject, generation
  and grants. Fairbooru owns password hashes, sessions and single-use links.
  """

  import Ecto.Query
  require Logger

  alias Philomena.Archive.Janny
  alias Philomena.Users.User
  alias Philomena.Volunteers.{Account, ResetWorker}
  alias Philomena.{Mailer, Multi, Repo, Users}

  @doc "Claim at most one invitation and report delivery without exposing the link to Janny."
  @spec process_invitation() :: :ok | :empty | :error
  def process_invitation do
    if Janny.enabled?() do
      case Janny.claim() do
        {:ok, claim} -> send_invitation(claim)
        :empty -> :empty
        :error -> :error
      end
    else
      :empty
    end
  end

  defp send_invitation(%{subject: subject, version: version, email: email} = claim) do
    {token, digest} = new_token()

    result =
      Multi.new()
      |> Multi.insert(:reservation, Account.claim(claim), on_conflict: :nothing)
      |> Multi.lock_one(:account, from(a in Account, where: a.subject == ^subject))
      |> Multi.run(:eligible, fn repo, %{account: account} ->
        validate_claim(repo, account, email, version)
      end)
      |> Multi.update(:pending, fn %{account: account} ->
        Account.invite(account, version, digest, claim.expires_at)
      end)
      |> Multi.merge(fn %{account: account} ->
        Users.put_revoke_volunteer_tokens(Multi.new(), account.user_id)
      end)
      |> Multi.transact()

    with {:ok, _} <- result,
         :gt <- DateTime.compare(claim.expires_at, DateTime.utc_now(:second)),
         :ok <- deliver(email, {:invitation, claim.expires_at}, token) do
      case Janny.report(subject, version, "sent") do
        :ok -> :ok
        _ -> :error
      end
    else
      _ ->
        Janny.report(subject, version, "failed")
        :error
    end
  end

  defp validate_claim(repo, account, email, version) do
    cond do
      account.email != email or version < account.version ->
        {:error, :stale}

      is_nil(account.user_id) ->
        if repo.exists?(from u in User, where: u.email == ^email),
          do: {:error, :conflict},
          else: {:ok, nil}

      version == account.version and is_nil(account.invitation_digest) ->
        {:error, :stale}

      repo.exists?(existing_user(account)) ->
        {:ok, nil}

      true ->
        {:error, :conflict}
    end
  end

  defp existing_user(account) do
    from u in Account.eligible_users(),
      where: u.id == ^account.user_id and u.email == ^account.email
  end

  @doc "Return only the recipient of a live invitation."
  @spec pending(term()) :: {:ok, String.t()} | :error
  def pending(token) do
    with true <- Janny.enabled?(),
         {:ok, digest} <- decode_token(token),
         %Account{email: email} <- Repo.one(Account.invited(digest)) do
      {:ok, email}
    else
      _ -> :error
    end
  end

  @doc "Bind a new ordinary user or renew the same previously invited local identity."
  @spec accept(term(), map()) :: {:ok, User.t()} | {:error, atom()}
  def accept(token, params) do
    with true <- Janny.enabled?(),
         {:ok, digest} <- decode_token(token),
         true <- Repo.exists?(Account.invited(digest)),
         {:ok, attrs} <- credentials(params, :invite) do
      Multi.new()
      |> Multi.lock_one(:account, Account.invited(digest))
      |> Multi.merge(fn %{account: account} -> register(account, attrs) end)
      |> Multi.update(:activated, fn %{account: account, user: user} ->
        Account.accept(account, user)
      end)
      |> Multi.merge(fn %{user: user} ->
        Users.put_revoke_volunteer_tokens(Multi.new(), user.id)
      end)
      # Report last under the row lock. Janny rejects a replaced or revoked
      # generation and treats a retry after an uncertain commit as idempotent.
      |> Multi.run(:accepted, fn _, %{account: account, user: user} ->
        case Janny.report(account.subject, account.version, "accepted", user.name) do
          :ok -> {:ok, nil}
          :stale -> {:error, :stale}
          :error -> {:error, :unavailable}
        end
      end)
      |> Multi.transact()
      |> case do
        {:ok, %{user: user}} -> {:ok, user}
        {:error, :accepted, reason, _} -> {:error, reason}
        {:error, :user, changeset, _} -> {:error, registration_error(changeset)}
        _ -> {:error, :invalid}
      end
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid}
    end
  end

  defp register(%Account{user_id: nil, email: email}, attrs) do
    changeset =
      %User{}
      |> User.registration_changeset(checked_password(attrs), Map.put(attrs, :email, email))
      |> User.confirm_changeset()

    Users.put_volunteer_user(Multi.new(), changeset)
  end

  defp register(account, attrs) do
    Multi.new()
    |> Multi.lock_one(:previous, existing_user(account))
    |> Users.put_volunteer_user(fn %{previous: user} ->
      changeset = if user.name == attrs.name, do: user, else: User.name_changeset(user, attrs)
      User.password_changeset(changeset, checked_password(attrs), attrs)
    end)
  end

  defp registration_error(%{errors: errors}) do
    cond do
      errors[:name] || errors[:slug] -> :invalid_name
      errors[:password] -> :invalid_password
      true -> :conflict
    end
  end

  @doc "Verify a local volunteer password and the live Janny generation."
  @spec authenticate(term(), term()) :: {:ok, User.t(), String.t(), pos_integer()} | :error
  def authenticate(email, password)
      when is_binary(email) and is_binary(password) and byte_size(password) in 1..72 do
    with true <- Janny.enabled?() and valid_email?(email),
         query =
           from([a, u] in Account.active(), where: a.email == ^String.trim(email), select: {a, u}),
         {account, user} = Repo.one(query) || {nil, nil},
         true <- User.valid_password?(user, password) and active?(account) do
      {:ok, user, account.subject, account.version}
    else
      _ -> :error
    end
  end

  def authenticate(_, _), do: :error

  @doc "Read the local session binding. The browser authentication plug rechecks Janny."
  @spec session_identity(pos_integer()) :: {:ok, String.t(), pos_integer()} | :error
  def session_identity(user_id) when is_integer(user_id) do
    case Repo.one(from a in Account.active(), where: a.user_id == ^user_id) do
      %Account{} = account -> {:ok, account.subject, account.version}
      nil -> :error
    end
  end

  def session_identity(_), do: :error

  @doc "Queue a recovery attempt without placing an email address or reset token in Exq."
  @spec request_reset(term()) :: :ok
  def request_reset(email) when is_binary(email) do
    if Janny.enabled?() and valid_email?(email) do
      id = Ecto.UUID.generate()
      query = from a in Account.active(), where: a.email == ^String.trim(email)

      Repo.update_all(query,
        set: [reset_request_id: id, reset_requested_at: DateTime.utc_now(:second)]
      )

      # Queue the same opaque ID for known and unknown mailboxes. Do not
      # include an exception, address or recovery credential in the log.
      if enqueue_reset(id) == :error do
        Logger.warning("Volunteer recovery queue unavailable, retrying once")

        if enqueue_reset(id) == :error do
          Logger.error("Volunteer recovery could not be queued after retry")
        end
      end
    end

    :ok
  end

  def request_reset(_), do: :ok

  defp enqueue_reset(id) do
    case Exq.enqueue(Exq, "indexing", ResetWorker, [id]) do
      {:ok, _job} -> :ok
      _ -> :error
    end
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  @doc "Deliver a queued request only while it is current, eligible and active in Janny."
  @spec deliver_reset(Ecto.UUID.t()) :: :ok | :error
  def deliver_reset(id) do
    # A previous release may have queued a reset before Art access was disabled.
    if Janny.enabled?(), do: process_reset(id), else: :ok
  end

  defp process_reset(id) do
    query = Account.requested(id)

    case Repo.one(query) do
      nil ->
        :ok

      %Account{subject: subject, version: version} = account ->
        case Janny.resolve(:volunteer, subject) do
          {:ok, %{active: true, version: ^version}} -> send_reset(account, query)
          {:ok, _} -> :ok
          :error -> :error
        end
    end
  end

  defp send_reset(account, query) do
    {token, digest} = new_token()
    expires = DateTime.add(DateTime.utc_now(:second), Account.reset_minutes(), :minute)

    with {1, _} <- Repo.update_all(query, set: [reset_digest: digest, reset_expires_at: expires]),
         :ok <- deliver(account.email, :reset, token) do
      Repo.update_all(query, set: [reset_request_id: nil, reset_requested_at: nil])
      :ok
    else
      {0, _} -> :ok
      :error -> :error
    end
  end

  @doc "Consume a recovery link once, invalidating all sessions without unlocking an account."
  @spec reset(term(), map()) ::
          {:ok, User.t()}
          | {:error, :invalid_password | :password_mismatch | :compromised_password}
          | :error
  def reset(token, params) do
    with true <- Janny.enabled?(),
         {:ok, digest} <- decode_token(token),
         true <- Repo.exists?(Account.resettable(digest)),
         {:ok, attrs} <- credentials(params, :reset) do
      query = from [a, u] in Account.resettable(digest), select: {a, u}

      Multi.new()
      |> Multi.lock_one(:binding, query)
      |> Multi.run(:active, fn _, %{binding: {account, _}} ->
        if active?(account), do: {:ok, nil}, else: {:error, :stale}
      end)
      |> Users.put_volunteer_user(fn %{binding: {_, user}} ->
        User.password_changeset(user, checked_password(attrs), attrs)
      end)
      |> Multi.update(:consumed, fn %{binding: {account, _}} ->
        Account.consume_reset(account)
      end)
      |> Multi.merge(fn %{user: user} ->
        Users.put_revoke_volunteer_tokens(Multi.new(), user.id)
      end)
      |> Multi.transact()
      |> case do
        {:ok, %{user: user}} -> {:ok, user}
        {:error, :user, _, _} -> {:error, :invalid_password}
        _ -> :error
      end
    else
      {:error, reason} -> {:error, reason}
      _ -> :error
    end
  end

  defp active?(%Account{subject: subject, version: version}) do
    match?({:ok, %{active: true, version: ^version}}, Janny.resolve(:volunteer, subject))
  end

  defp valid_email?(email),
    do: byte_size(email) in 3..160 and String.valid?(email) and not String.contains?(email, "\0")

  # Check for compromised passwords before taking row locks. The changeset
  # callback then accepts only that exact password without a second API call.
  defp credentials(params, action) do
    with {:ok, attrs} <- Account.credentials(params, action) do
      if Users.password_compromised?(attrs.password),
        do: {:error, :compromised_password},
        else: {:ok, attrs}
    end
  end

  defp checked_password(%{password: checked}), do: &(&1 != checked)

  defp new_token do
    raw = :crypto.strong_rand_bytes(32)
    {Base.url_encode64(raw, padding: false), :crypto.hash(:sha256, raw)}
  end

  defp decode_token(token) when is_binary(token) and byte_size(token) == 43 do
    with {:ok, raw} <- Base.url_decode64(token, padding: false),
         ^token <- Base.url_encode64(raw, padding: false) do
      {:ok, :crypto.hash(:sha256, raw)}
    else
      _ -> :error
    end
  end

  defp decode_token(_), do: :error

  defp deliver(email, purpose, token) do
    {subject, path, expiry} =
      case purpose do
        {:invitation, deadline} ->
          {"Your Fairbooru invitation", "/invitations/accept",
           "at " <> Calendar.strftime(deadline, "%Y-%m-%d %H:%M:%S UTC")}

        :reset ->
          {"Reset your Fairbooru password", "/password/reset",
           "in #{Account.reset_minutes()} minutes"}
      end

    origin = Application.fetch_env!(:philomena, :archive_origin)

    subject =
      if origin == "https://dev.fairbooru.org", do: "[Development] " <> subject, else: subject

    base_path = Application.get_env(:philomena, :fairbooru_base_path, "")
    url = origin <> base_path <> path <> "#" <> token
    body = "#{subject}\n\n#{url}\n\nThis single-use link expires #{expiry}."

    Swoosh.Email.new(to: {email, email}, subject: subject, text_body: body)
    |> Mailer.format_message()
    |> Mailer.deliver()
    |> case do
      {:ok, _} -> :ok
      _ -> :error
    end
  catch
    _, _ -> :error
  end
end
