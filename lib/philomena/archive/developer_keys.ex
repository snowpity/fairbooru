defmodule Philomena.Archive.DeveloperKeys do
  @moduledoc """
  One personal, read-only key for the current developer assignment on this site.
  A new assignment cannot reactivate a key from a previous staff year.
  """

  import Ecto.Query

  alias Philomena.Archive.DeveloperKeys.Key
  alias Philomena.Archive.Janny
  alias Philomena.Attribution.Actor
  alias Philomena.Repo
  alias Philomena.Users.User

  @doc "Return only the issue time, or nil if the current assignment has no key."
  @spec load_key(Actor.t()) :: {:ok, DateTime.t() | nil} | {:error, :unauthorized}
  def load_key(actor) do
    with {:ok, version} <- authorize(actor) do
      query = current_key(actor, version)
      {:ok, Repo.one(from k in query, select: k.issued_at)}
    end
  end

  @doc """
  Issue or atomically replace a key. The plaintext is available only in this result.
  The user's Art permissions alone never authorize key management.
  """
  @spec create_key(Actor.t()) :: {:ok, String.t()} | {:error, :unauthorized}
  def create_key(actor) do
    with {:ok, version} <- authorize(actor) do
      token = "fbdev_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      record = %Key{
        user_id: actor.user.id,
        subject: actor.workspace_subject,
        origin: origin(),
        version: version,
        digest: :crypto.hash(:sha256, token),
        issued_at: DateTime.utc_now(:second)
      }

      Repo.insert!(record,
        on_conflict: {:replace_all_except, [:user_id]},
        conflict_target: :user_id,
        log: false
      )

      {:ok, token}
    end
  end

  @doc "Revoke the caller's key without ending their browser session or developer access."
  @spec delete_key(Actor.t()) :: :ok | {:error, :unauthorized}
  def delete_key(actor) do
    with {:ok, version} <- authorize(actor) do
      Repo.delete_all(current_key(actor, version))
      :ok
    end
  end

  @doc """
  Verify the local account and the live developer assignment on every API request.
  Missing keys, revoked assignments and provider failures all return :error.
  """
  @spec authenticate(term()) :: {:ok, User.t(), pos_integer()} | :error
  def authenticate(<<"fbdev_", _::binary-size(43)>> = token) do
    digest = :crypto.hash(:sha256, token)

    query =
      from k in Key,
        join: u in User,
        on: k.user_id == u.id and k.subject == u.google_subject,
        where: k.digest == ^digest and k.origin == ^origin(),
        where: is_nil(u.locked_at) and is_nil(u.deleted_at) and not is_nil(u.confirmed_at),
        select: {u, k.version}

    with {user, version} <- Repo.one(query, log: false),
         {:ok, ^version} <- developer_version(user.google_subject) do
      {:ok, Repo.preload(user, [:settings, :current_filter]), version}
    else
      _ -> :error
    end
  end

  def authenticate(_token), do: :error

  defp authorize(%Actor{
         user: %User{
           id: id,
           google_subject: sub,
           confirmed_at: confirmed,
           locked_at: nil,
           deleted_at: nil
         },
         workspace_subject: sub,
         archive_access: access,
         ban: nil
       })
       when is_binary(sub) and not is_nil(confirmed) do
    # The session plug has already verified the developer appointment for this request.
    # A Workspace lead has a different appointment and needs their own developer check.
    case access do
      %{kind: :developer, user_id: ^id, subject: ^sub, grants: [:view_private], version: version}
      when is_integer(version) and version > 0 ->
        {:ok, version}

      %{kind: :workspace, user_id: ^id, subject: ^sub} ->
        developer_version(sub)

      nil ->
        developer_version(sub)

      _ ->
        {:error, :unauthorized}
    end
  end

  defp authorize(_actor), do: {:error, :unauthorized}

  defp developer_version(subject) do
    case Janny.resolve(:developer, subject) do
      {:ok, %{active: true, grants: [:view_private], version: version}} -> {:ok, version}
      _ -> {:error, :unauthorized}
    end
  end

  defp current_key(actor, version) do
    from k in Key,
      where: k.user_id == ^actor.user.id and k.subject == ^actor.workspace_subject,
      where: k.version == ^version and k.origin == ^origin()
  end

  defp origin, do: Application.fetch_env!(:philomena, :archive_origin)
end
