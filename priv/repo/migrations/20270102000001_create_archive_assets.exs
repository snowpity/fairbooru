defmodule Philomena.Repo.Migrations.CreateArchiveAssets do
  use Ecto.Migration

  def change do
    create table(:archive_assets, primary_key: false) do
      add :id, references(:images, type: :integer), primary_key: true
      add :name, :string, size: 120, null: false
      add :owner_id, references(:users, type: :integer, on_delete: :nilify_all)
      add :latest_id, references(:images, type: :integer)
      add :public_id, references(:images, type: :integer)
    end

    create unique_index(:archive_assets, [:name])

    alter table(:images) do
      add :asset_id, references(:archive_assets, type: :integer)
      add :asset_version, :integer, null: false, default: 1
      add :review_state, :text, null: false, default: "ready"
    end

    create unique_index(:images, [:asset_id, :asset_version], where: "asset_id IS NOT NULL")

    create constraint(:images, :archive_review,
             check:
               "review_state = 'ready' OR (review_state = 'needs_tagging' AND visibility = 'private')"
           )

    create table(:archive_batches) do
      add :user_id, references(:users, type: :integer, on_delete: :delete_all), null: false
      add :tag, :text, null: false
      add :rating, :text, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:archive_batches, [:user_id, :id])

    create table(:archive_batch_items) do
      add :batch_id, references(:archive_batches, on_delete: :delete_all), null: false
      add :digest, :string, size: 128, null: false
      add :name, :string, size: 120, null: false
      add :rating, :text, null: false
      add :image_id, references(:images, type: :integer)
      add :target_id, references(:images, type: :integer)
      add :choice, :text
      add :status, :text, null: false, default: "pending"
      timestamps(type: :utc_datetime)
    end

    create unique_index(:archive_batch_items, [:batch_id, :digest])
    create index(:archive_batch_items, [:image_id])
  end
end
