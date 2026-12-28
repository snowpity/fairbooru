defmodule Philomena.Repo.Migrations.AddImageImportCredit do
  use Ecto.Migration

  def change do
    alter table(:images) do
      add :import_credit, :map
    end

    create unique_index(:images, ["(import_credit->>'post_url')"],
             name: :images_import_post_url_index,
             where: "import_credit IS NOT NULL"
           )
  end
end
