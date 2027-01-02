defmodule Philomena.Images.Batch do
  @moduledoc false
  use Ecto.Schema

  schema "archive_batches" do
    field :user_id, :integer
    field :tag, :string
    field :rating, :string
    timestamps(type: :utc_datetime)
  end
end
