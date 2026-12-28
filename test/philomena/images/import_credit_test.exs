defmodule Philomena.Images.ImportCreditTest do
  use Philomena.DataCase, async: true

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures

  alias Philomena.Images.{Image, ImportCredit}

  @post %{
    provider: "derpibooru",
    id: 960_000_001,
    post_url: "https://derpibooru.org/images/960000001",
    tags: ["artist:sample", "oc:sample pony", "artist:example", "safe", "artist:sample"],
    source_urls: ["http://artist.example.test/art/42", "https://artist.example.test/art/42"]
  }

  test "preserves artist names and distinct public references, independent of local tags" do
    assert {:ok, %ImportCredit{} = credit} = ImportCredit.build(@post)
    assert credit.artists == ["sample", "example"]
    assert credit.sources == ["https://artist.example.test/art/42"]

    assert {:ok, stored} =
             image_fixture(tags: "safe, poster")
             |> change()
             |> Image.import_credit_changeset(credit)
             |> Repo.update()

    assert Repo.reload!(stored).import_credit == credit

    assert {:ok, %{artists: [], sources: []}} =
             ImportCredit.build(%{@post | tags: [], source_urls: []})
  end

  test "ordinary upload parameters cannot impersonate an import" do
    attrs = %{"import_credit" => %{"post_url" => @post.post_url}}
    changeset = Image.creation_changeset(%Image{}, attrs, actor())
    assert get_field(changeset, :import_credit) == nil
    assert Image.import_credit_changeset(changeset, nil) == changeset
    assert ImportCredit.public_fields(nil) == %{}
  end

  test "the database arbitrates concurrent claims to the same source post" do
    assert {:ok, credit} = ImportCredit.build(@post)
    image_fixture(import_credit: credit)
    other = image_fixture()

    assert {:error, changeset} =
             other |> change() |> Image.import_credit_changeset(credit) |> Repo.update()

    assert {_, [constraint: :unique, constraint_name: "images_import_post_url_index"]} =
             changeset.errors[:import_credit]
  end

  test "rejects malformed, secret-bearing or excessive links instead of dropping attribution" do
    for link <- [
          "javascript:alert(1)",
          "https://user:pw@example.test/art",
          "https://localhost/private",
          "https://127.0.0.1/private",
          "https://[::1]/private",
          "https://art.example.test:444/file",
          "https://art.example.test/file?token=secret",
          "https://art.example.test/file?%6Bey=secret",
          "https://art.example.test/file#access_token=secret",
          "https://art.example.test/" <> String.duplicate("a", 2048),
          nil
        ] do
      assert {:error, :invalid_credit} =
               ImportCredit.build(%{@post | source_urls: @post.source_urls ++ [link]})
    end

    assert {:error, :invalid_credit} =
             ImportCredit.build(%{
               @post
               | source_urls: List.duplicate("https://art.example.test", 21)
             })

    assert {:error, :invalid_credit} = ImportCredit.build(%{@post | id: 99})
    assert {:error, :invalid_credit} = ImportCredit.build(%{@post | tags: ["artist:"]})

    assert {:error, :invalid_credit} =
             ImportCredit.build(%{@post | tags: List.duplicate("artist:sample", 129)})
  end
end
