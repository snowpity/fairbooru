defmodule Philomena.Repo.Migrations.AddGoogleSubjectToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :google_subject, :string, size: 255
    end

    create unique_index(:users, [:google_subject],
             name: :index_users_on_google_subject,
             where: "google_subject IS NOT NULL"
           )

    create table(:workspace_login_states, primary_key: false) do
      add :digest, :binary, primary_key: true
      add :expires_at, :bigint, null: false
    end

    create index(:workspace_login_states, [:expires_at])
  end
end
