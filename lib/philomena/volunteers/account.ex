defmodule Philomena.Volunteers.Account do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Philomena.Users.User

  @reset_minutes 30
  def reset_minutes, do: @reset_minutes

  @primary_key {:subject, Ecto.UUID, autogenerate: false, redact: true}
  schema "volunteer_accounts" do
    field :email, :string, redact: true
    field :version, :integer
    belongs_to :user, User
    field :invitation_digest, :binary, redact: true
    field :invitation_expires_at, :utc_datetime
    field :reset_request_id, Ecto.UUID, redact: true
    field :reset_requested_at, :utc_datetime
    field :reset_digest, :binary, redact: true
    field :reset_expires_at, :utc_datetime
  end

  def claim(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:subject, :version, :email])
    |> validate_required([:subject, :version, :email])
    |> validate_number(:version, greater_than: 0, less_than_or_equal_to: 2_147_483_647)
    |> validate_length(:email, max: 160)
    |> validate_format(:email, ~r/\A[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,64}\z/)
  end

  # Neither a user ID nor an address can be supplied on the form. Reject
  # passwords longer than bcrypt's byte limit, including multibyte input.
  @credentials %{name: :string, password: :string, password_confirmation: :string}
  def credentials(attrs, action) when is_map(attrs) do
    fields = if action == :invite, do: [:name, :password], else: [:password]

    changeset =
      {%{}, @credentials}
      |> cast(attrs, fields ++ [:password_confirmation])
      |> validate_required(fields)
      |> validate_change(:name, &validate_display_name/2)
      |> validate_confirmation(:password, required: true)
      |> validate_length(:password, min: 12)
      |> validate_length(:password, max: 72, count: :bytes)
      |> validate_format(:password, ~r/\A[^\x00]+\z/)

    cond do
      changeset.errors[:name] -> {:error, :invalid_name}
      changeset.errors[:password] -> {:error, :invalid_password}
      changeset.errors[:password_confirmation] -> {:error, :password_mismatch}
      changeset.valid? -> {:ok, apply_changes(changeset)}
      true -> {:error, :invalid_password}
    end
  end

  def credentials(_, _), do: {:error, :invalid_password}

  # Janny's roster limit is 50 UTF-16 code units. A single grapheme may
  # contain several, so the normal User name length check alone is insufficient.
  defp validate_display_name(:name, name) do
    name = String.trim(name)

    if byte_size(name) <= 150 and String.valid?(name) and
         byte_size(:unicode.characters_to_binary(name, :utf8, :utf16)) <= 100 and
         not Regex.match?(~r/\p{Cc}/u, name),
       do: [],
       else: [name: "is invalid"]
  end

  def invite(account, version, digest, expires_at) do
    change(account,
      version: version,
      invitation_digest: digest,
      invitation_expires_at: expires_at,
      reset_request_id: nil,
      reset_requested_at: nil,
      reset_digest: nil,
      reset_expires_at: nil
    )
  end

  def accept(account, user) do
    change(account, user_id: user.id, invitation_digest: nil, invitation_expires_at: nil)
  end

  def consume_reset(account) do
    change(account,
      reset_request_id: nil,
      reset_requested_at: nil,
      reset_digest: nil,
      reset_expires_at: nil
    )
  end

  def invited(digest) do
    from a in __MODULE__,
      where:
        a.invitation_digest == ^digest and a.invitation_expires_at > ^DateTime.utc_now(:second)
  end

  def eligible_users do
    from u in User,
      where: u.role == "user" and is_nil(u.google_subject),
      where: is_nil(u.deleted_at) and is_nil(u.locked_at) and not is_nil(u.confirmed_at)
  end

  # A pending re-invitation suspends the old password and every reset path.
  def active do
    from a in __MODULE__,
      join: u in ^eligible_users(),
      on: u.id == a.user_id and u.email == a.email,
      where: is_nil(a.invitation_digest)
  end

  def resettable(digest) do
    from a in active(),
      where: a.reset_digest == ^digest and a.reset_expires_at > ^DateTime.utc_now(:second)
  end

  def requested(id) do
    from a in active(),
      where: a.reset_request_id == ^id and a.reset_requested_at > ago(@reset_minutes, "minute")
  end
end
