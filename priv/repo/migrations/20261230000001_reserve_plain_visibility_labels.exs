defmodule Philomena.Repo.Migrations.ReservePlainVisibilityLabels do
  use Ecto.Migration

  # Match Tag.clean_tag_name/1, including trimming underscores and Unicode spaces.
  @padding ~S"[[:space:]_\u0085\u00a0\u1680\u180e\u2000-\u200f\u2028\u2029\u202f\u205f\u3000\ufeff]*"
  @bracketed "^#{@padding}\\[(public|private)\\]#{@padding}$"
  @reserved "^#{@padding}(public|private|\\[(public|private)\\])#{@padding}$"

  def up do
    # Keep every tag ID, attribution, alias, implication and image association.
    # Never infer publication consent from the name of an existing tag.
    execute "LOCK TABLE tags IN SHARE ROW EXCLUSIVE MODE"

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

    replace_constraint(@reserved)
  end

  # Do not restore quarantined names or change any image's visibility.
  def down, do: replace_constraint(@bracketed)

  defp replace_constraint(pattern) do
    drop constraint(:tags, :tags_reserved_visibility_check)
    create constraint(:tags, :tags_reserved_visibility_check, check: "name !~* '#{pattern}'")
  end
end
