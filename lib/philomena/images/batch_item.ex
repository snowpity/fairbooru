defmodule Philomena.Images.BatchItem do
  @moduledoc false
  use Ecto.Schema

  schema "archive_batch_items" do
    field :batch_id, :integer
    field :digest, :string
    field :name, :string
    field :rating, :string
    field :image_id, :integer
    field :target_id, :integer
    field :choice, :string
    field :status, :string, default: "pending"
    timestamps(type: :utc_datetime)
  end
end
