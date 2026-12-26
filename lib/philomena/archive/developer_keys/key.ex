defmodule Philomena.Archive.DeveloperKeys.Key do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:user_id, :id, autogenerate: false}
  schema "archive_developer_keys" do
    field :subject, :string, redact: true
    field :origin, :string
    field :version, :integer
    field :digest, :binary, redact: true
    field :issued_at, :utc_datetime
  end
end
