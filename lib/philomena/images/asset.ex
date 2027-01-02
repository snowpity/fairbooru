defmodule Philomena.Images.Asset do
  @moduledoc "Stable identity shared by image revisions. The first image supplies the asset ID."
  use Ecto.Schema

  @primary_key {:id, :id, autogenerate: false}
  schema "archive_assets" do
    field :name, :string
    field :owner_id, :integer
    field :latest_id, :integer
    field :public_id, :integer
  end
end
