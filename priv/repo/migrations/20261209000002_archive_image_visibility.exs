defmodule Philomena.Repo.Migrations.ArchiveImageVisibility do
  use Ecto.Migration

  # Match Tag.clean_tag_name's case folding and trimming (including underscores).
  @reserved ~S"^[[:space:]_\u0085\u00a0\u1680\u180e\u2000-\u200f\u2028\u2029\u202f\u205f\u3000\ufeff]*\[(public|private)\][[:space:]_\u0085\u00a0\u1680\u180e\u2000-\u200f\u2028\u2029\u202f\u205f\u3000\ufeff]*$"

  def up do
    alter table(:images) do
      add :visibility, :string, null: false, default: "private"
      add :archive_deleted_at, :utc_datetime
    end

    create constraint(:images, :images_visibility_check,
             check: "visibility IN ('private', 'public')"
           )

    # Preserve existing tag IDs, attribution and relationships, never interpreting
    # a legacy name (including an alias or implication) as publication consent.
    execute """
    LOCK TABLE tags IN SHARE ROW EXCLUSIVE MODE
    """

    execute """
    DO $$
    DECLARE
      old_id integer;
      new_name text;
      suffix bigint;
    BEGIN
      FOR old_id IN SELECT id FROM tags WHERE name ~* '#{@reserved}' ORDER BY id LOOP
        new_name := 'archive legacy label ' || old_id;
        suffix := 0;
        WHILE EXISTS (SELECT 1 FROM tags WHERE name = new_name OR slug = replace(new_name, ' ', '+')) LOOP
          suffix := suffix + 1;
          new_name := 'archive legacy label ' || old_id || ' ' || suffix;
        END LOOP;
        UPDATE tags SET name = new_name, slug = replace(new_name, ' ', '+'),
          namespace = NULL, name_in_namespace = new_name WHERE id = old_id;
      END LOOP;
    END $$;
    """

    create constraint(:tags, :tags_reserved_visibility_check, check: "name !~* '#{@reserved}'")
  end

  def down do
    drop constraint(:tags, :tags_reserved_visibility_check)
    drop constraint(:images, :images_visibility_check)

    # Quarantined tag names are not reintroduced; deleted assets remain hidden.
    alter table(:images) do
      remove :archive_deleted_at
      remove :visibility
    end
  end
end
