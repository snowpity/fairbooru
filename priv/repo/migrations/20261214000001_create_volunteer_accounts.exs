defmodule Philomena.Repo.Migrations.CreateVolunteerAccounts do
  use Ecto.Migration

  def change do
    create table(:volunteer_accounts, primary_key: false) do
      add :subject, :uuid, primary_key: true
      add :email, :citext, null: false
      add :version, :bigint, null: false
      add :user_id, references(:users, type: :integer)
      add :invitation_digest, :binary
      add :invitation_expires_at, :utc_datetime
      add :reset_request_id, :uuid
      add :reset_requested_at, :utc_datetime
      add :reset_digest, :binary
      add :reset_expires_at, :utc_datetime
    end

    create unique_index(:volunteer_accounts, [:email])
    create unique_index(:volunteer_accounts, [:user_id])
    create unique_index(:volunteer_accounts, [:invitation_digest])
    create unique_index(:volunteer_accounts, [:reset_request_id])
    create unique_index(:volunteer_accounts, [:reset_digest])
  end
end
