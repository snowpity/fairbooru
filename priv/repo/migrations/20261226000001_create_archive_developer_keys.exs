defmodule Philomena.Repo.Migrations.CreateArchiveDeveloperKeys do
  use Ecto.Migration

  def change do
    create table(:archive_developer_keys, primary_key: false) do
      add :user_id, references(:users, type: :integer, on_delete: :delete_all), primary_key: true
      add :subject, :text, null: false
      add :origin, :text, null: false
      add :version, :bigint, null: false
      add :digest, :binary, null: false
      add :issued_at, :utc_datetime, null: false
    end

    create unique_index(:archive_developer_keys, [:digest])
  end
end
