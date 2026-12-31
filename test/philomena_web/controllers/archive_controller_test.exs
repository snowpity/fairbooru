defmodule PhilomenaWeb.ArchiveControllerTest do
  use PhilomenaWeb.ConnCase, async: true
  @endpoint PhilomenaWeb.Endpoint

  import Ecto.Query
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.{Archive, Repo}
  alias Philomena.Archive.Grants
  alias Philomena.Attribution.Actor
  alias Philomena.Filters.Filter
  alias Philomena.Galleries.{Gallery, Interaction}
  alias Philomena.ImageFeatures.ImageFeature
  alias Philomena.Images.Image
  alias Philomena.Users.User

  test "archive routes use the established themed shell and only mounted navigation", %{
    conn: conn
  } do
    response = get(conn, "/sessions/new")
    body = html_response(response, 200)
    assert get_resp_header(response, "content-type") == ["text/html; charset=utf-8"]
    assert body =~ ~s(id="container")
    assert body =~ ~s(class="header mf-header")
    assert body =~ ~s(class="header header--secondary mf-nav")
    assert body =~ ~s(name="color-scheme")
    refute body =~ "mf-theme"
    refute body =~ "data-archive-theme"
    assert body =~ ~s(id="content")
    assert body =~ ~s(id="footer")
    assert body =~ ~s(/css/application.css)
    assert body =~ ~s(/css/fairbooru/balloon.webp)
    refute body =~ ~s(/css/light-blue.css)
    refute body =~ ~s(/css/dark-blue.css)
    assert body =~ ~s(aria-label="Archive sections")

    for path <- ["/images", "/tags", "/galleries", "/rules", "/sessions/new"] do
      assert String.contains?(body, "href=" <> <<34>> <> path)
    end

    for closed <- [
          "/activity",
          "/forums",
          "/channels",
          "/commissions",
          "/notifications",
          "/admin",
          "/passwords",
          "/registrations",
          "/filters"
        ] do
      refute String.contains?(body, "href=" <> <<34>> <> closed)
    end
  end

  test "Evening Plum ignores old appearance cookies", %{conn: conn} do
    for value <- ["dark", "soiree", "fair-flyer", "light", "other"] do
      body =
        conn
        |> put_req_cookie("fairbooru_theme", value)
        |> get("/galleries")
        |> html_response(200)

      assert body =~ ~s(content="dark")
      refute body =~ "mf-theme"
      refute body =~ "data-archive-theme"
      assert body =~ ~s(class="block mf-albums")
      refute body =~ "mf-scrapbook"
      refute body =~ "Include private"
      refute body =~ "Submit art"
    end
  end

  test "artwork cards keep credits separate from status and the full image lists searchable tags",
       %{conn: conn} do
    image =
      image_fixture(
        visibility: "public",
        tags: "safe, artist:blue_pencil, oc:sky dancer, pony, stars, clouds, moon, night"
      )

    image_fixture(tags: "safe, stars, poster")

    grid = get(conn, "/images", %{"q" => "stars"}) |> html_response(200)
    assert grid =~ ~s(class="mf-credit")
    assert grid =~ ~s(>blue_pencil</span>)
    assert grid =~ ~s(class="media-list")

    assert grid =~
             ~r/media-box__header.*?blue_pencil.*?data-visibility="public".*?media-box__content/s

    assert grid =~ "oc:sky dancer"
    assert grid =~ ~s(data-visibility="public")
    refute grid =~ "Include private"

    body = get(conn, "/images/#{image.id}") |> html_response(200)
    assert body =~ "mf-tag-panel"

    for category <- ~w(public rating origin oc species general) do
      assert body =~ ~s(data-tag-category="#{category}")
    end

    assert body =~ ~s(href="/search?q=oc%3Asky+dancer&amp;scope=public")
    assert body =~ ~s(href="/search?q=public&amp;scope=public")
    refute body =~ "[public]"
    refute body =~ "Make private"
    assert body =~ ~r/>stars<\/span>\s*<span class="mf-tag-count">1<\/span>/
    refute body =~ "mf-tag-editor"
    refute body =~ "poster"

    index = get(conn, "/tags") |> html_response(200)
    assert index =~ ~s(data-tag-category="origin")
    assert index =~ ~s(href="/search?q=artist%3Ablue_pencil&amp;scope=public")
    refute index =~ "poster"
  end

  test "the tag directory lists every visible tag with OCs and artists first", %{conn: conn} do
    labels = Enum.map(1..110, &"label #{&1}")
    tags = ["safe", "oc:soiree", "oc:fair flyer", "artist:sample", "pony" | labels]
    image_fixture(visibility: "public", tags: Enum.join(tags, ", "))
    image_fixture(tags: "safe, oc:secret, artist:unpublished")

    directory = get(conn, "/tags?page=3&per_page=2") |> html_response(200)
    assert directory =~ ~r/oc:fair flyer.*oc:soiree.*artist:sample.*safe.*pony.*label 1</s
    for label <- labels, do: assert(directory =~ ">#{label}</span>")
    refute directory =~ "oc:secret"
    refute directory =~ "artist:unpublished"
    refute directory =~ "mf-pages"
    refute get(conn, "/tags?scope=all") |> html_response(200) =~ "oc:secret"
    assert response(get(conn, "/tags/missing"), 404) == "Not found."

    api = get(conn, "/api/v1/json/search/tags") |> json_response(200)
    assert api["total"] == length(tags)
    assert length(api["tags"]) == 25
    refute Map.has_key?(hd(api["tags"]), "category")
  end

  test "the grid defaults to 100 images and paging preserves the search and sort", %{conn: conn} do
    created = DateTime.add(DateTime.utc_now(:second), -300)

    for _ <- 1..101 do
      image_fixture(visibility: "public", tags: "safe, shared", created_at: created)
    end

    first = get(conn, "/") |> html_response(200)
    assert first =~ "Page 1 of 2"
    assert first =~ ~s(href="/?page=2&amp;per_page=100")
    assert length(Regex.scan(~r/<article [^>]*data-image-id="/, first)) == 100
    assert first =~ ~s(loading="lazy")
    refute first =~ ~s(rel="prev")

    last = get(conn, "/?page=2") |> html_response(200)
    assert last =~ "Page 2 of 2"
    assert length(Regex.scan(~r/<article [^>]*data-image-id="/, last)) == 1
    refute last =~ ~s(rel="next")

    query = "q=shared&scope=public&sd=asc&sf=id"
    search = get(conn, "/search?page=6&per_page=10&#{query}") |> html_response(200)
    assert search =~ ~s(aria-current="page">6</span>)
    assert search =~ ~s(max="11")
    assert search =~ ~s(name="sf" type="hidden" value="id")
    assert search =~ ~s(aria-label="Page 11")
    assert length(Regex.scan(~r/class="mf-page-gap"/, search)) == 2

    for params <- ["page=5&per_page=10", "page=7&per_page=10", "page=1&per_page=50"] do
      assert search =~ String.replace("/search?#{params}&#{query}", "&", "&amp;")
    end

    assert redirected_to(get(conn, "/images?page=9&q=shared")) ==
             "/images?page=2&per_page=100&q=shared"

    assert get(conn, "/images?per_page=101").status == 400
    assert length(json_response(get(conn, "/api/v1/json/search/images"), 200)["images"]) == 25
  end

  test "compact captions prefer the artist, then characters, then a subject", %{
    conn: conn
  } do
    image_fixture(visibility: "public", tags: "safe, artist:blue_pencil, panorama")
    image_fixture(visibility: "public", tags: "safe, oc:sky dancer, panorama")
    image_fixture(visibility: "public", tags: "safe, oc, panorama")
    grid = get(conn, "/images", %{"q" => "panorama"}) |> html_response(200)
    assert grid =~ ~s(>blue_pencil</span>)
    assert grid =~ ~s(class="mf-credit">sky dancer</span>)
    assert grid =~ ~s(class="mf-credit">panorama</span>)
    refute grid =~ "mf-subjects"
  end

  test "archive listings render empty states", %{
    conn: conn
  } do
    images = get(conn, "/images") |> html_response(200)
    assert images =~ "Images"
    assert images =~ "0 matching images"
    assert images =~ "No images match this search."
    assert images =~ "class=\"block__header"

    galleries = get(conn, "/galleries") |> html_response(200)
    assert galleries =~ "No galleries contain matching published images."

    tags = get(conn, "/tags") |> html_response(200)
    assert tags =~ "No tags occur on matching images."
  end

  test "public API, counts, HTML, random, featured, gallery and embeds use current SQL rows", %{
    conn: conn
  } do
    pub = image_fixture(visibility: "public", tags: "shown")
    priv = image_fixture(tags: "secret-only")
    hidden = image_fixture(visibility: "public", hidden_from_users: true)
    unapproved = image_fixture(visibility: "public", approved: false)
    user = confirmed_user_fixture()
    gallery = Repo.insert!(%Gallery{user_id: user.id, title: "Mixed", thumbnail_id: priv.id})

    for {image, pos} <- [{priv, 0}, {pub, 1}] do
      Repo.insert!(%Interaction{gallery_id: gallery.id, image_id: image.id, position: pos})
    end

    Repo.insert!(%ImageFeature{user_id: user.id, image_id: pub.id})
    pub_id = pub.id

    Repo.update_all(
      where(ImageFeature, image_id: ^pub_id),
      set: [created_at: DateTime.add(DateTime.utc_now(:second), -3600)]
    )

    Repo.insert!(%ImageFeature{user_id: user.id, image_id: priv.id})

    assert %{"total" => 1, "images" => [%{"id" => id, "tags" => labels}]} =
             json_response(get(conn, "/api/v1/json/search/images"), 200)

    assert id == pub.id and labels == ["[public]", "shown"]

    assert %{"provider_name" => "Fairbooru", "derpibooru_tags" => ["[public]", "shown"]} =
             json_response(
               get(conn, "/api/v1/json/oembed", %{"url" => "/images/#{pub.id}"}),
               200
             )

    assert %{"total" => 0} =
             json_response(get(conn, "/api/v1/json/search", %{"q" => "[private]"}), 200)

    assert %{"total" => 1} =
             json_response(get(conn, "/api/v1/json/search", %{"q" => "[public], shown"}), 200)

    assert %{"tags" => [%{"name" => "shown", "images" => 1}]} =
             json_response(get(conn, "/api/v1/json/search/tags"), 200)

    assert %{"galleries" => [%{"image_count" => 1}]} =
             json_response(get(conn, "/api/v1/json/search/galleries"), 200)

    album = html_response(get(conn, "/galleries/#{gallery.id}"), 200)
    assert album =~ "1 matching images"
    assert album =~ ~s(href="/galleries/#{gallery.id}?page=1&amp;per_page=50")

    galleries = html_response(get(conn, "/galleries"), 200)
    assert galleries =~ ~s(aria-label="Gallery pages")
    assert galleries =~ ~s(href="/galleries?page=1&amp;per_page=75")
    assert redirected_to(get(conn, "/images/random")) == "/images/#{pub.id}"

    assert %{"image" => %{"id" => featured_id}} =
             json_response(get(conn, "/api/v1/json/images/featured"), 200)

    assert featured_id == pub.id

    for asset <- [priv, hidden, unapproved] do
      assert response(get(conn, "/images/#{asset.id}"), 404) == "Not found."

      assert json_response(get(conn, "/api/v1/json/images/#{asset.id}"), 404) == %{
               "error" => "Not found"
             }

      assert json_response(
               get(conn, "/api/v1/json/oembed", %{"url" => "/images/#{asset.id}"}),
               404
             ) == %{"error" => "Not found"}
    end

    # No index job or refresh between publishing and unpublishing.
    Repo.update!(Ecto.Changeset.change(pub, visibility: "private"))

    assert %{"total" => 0, "images" => []} =
             json_response(get(conn, "/api/v1/json/search/images"), 200)

    assert %{"total" => 0} = json_response(get(conn, "/api/v1/json/search/galleries"), 200)
  end

  test "a key or legacy admin session is not a website grant", %{conn: conn} do
    user = admin_user_fixture()
    asset = image_fixture()
    legacy = log_in_user(conn, user)

    assert %{"error" => "Not found"} =
             json_response(
               get(legacy, "/api/v1/json/images/#{asset.id}", %{
                 "key" => user.authentication_token
               }),
               404
             )

    assert response(
             post(legacy, "/api/v1/json/images", %{"key" => user.authentication_token}),
             404
           ) == ""

    assert response(
             post(legacy, "/archive/actions", %{"id" => asset.id, "action" => "publish"}),
             403
           ) == "Not permitted."

    assert Repo.get!(Image, asset.id).visibility == "private"
  end

  test "publication keeps staff identity, filenames, hashes and source links internal", %{
    conn: conn
  } do
    source = "https://internal.example.org/art/reference.png"

    image =
      image_fixture(
        visibility: "public",
        tags: "safe, poster",
        sources: [source],
        image_name: "staff.png"
      )

    for url <- ["/images?q=poster", "/images/#{image.id}"] do
      page = html_response(get(conn, url), 200)
      assert page =~ "data-image-id="
      refute page =~ "data-source-url"
      refute page =~ source
      refute page =~ "staff.png"
      refute page =~ image.image_sha512_hash
    end

    detail = json_response(get(conn, "/api/v1/json/images/#{image.id}"), 200)["image"]
    [listed] = json_response(get(conn, "/api/v1/json/search/images"), 200)["images"]

    for data <- [detail, listed] do
      assert data["id"] == image.id
      assert data["visibility"] == "public"

      for key <- ~w(uploader uploader_id name orig_sha512_hash sha512_hash source_url source_urls) do
        refute Map.has_key?(data, key)
      end
    end

    embed =
      json_response(get(conn, "/api/v1/json/oembed", %{"url" => "/images/#{image.id}"}), 200)

    refute Map.has_key?(embed, "author_url")
    assert embed["cache_age"] == 0
    refute source in Map.values(embed)

    for query <- [
          "file_name:staff.png",
          "safe, -file_name:staff.png",
          "orig_sha512_hash:abcd",
          "sha512_hash:abcd"
        ] do
      assert get(conn, "/api/v1/json/search/images", %{"q" => query}).status == 400
    end
  end

  test "watched RSS includes links for only published watched images", %{conn: conn} do
    user = confirmed_user_fixture()
    visible = image_fixture(visibility: "public", tags: "safe")
    private = image_fixture(tags: "safe")
    [tag] = visible.tags

    user
    |> User.watched_tags_changeset([tag.id])
    |> Repo.update!()

    response_conn = get(conn, "/api/v1/rss/watched?key=#{user.authentication_token}")
    body = response(response_conn, 200)

    assert response_content_type(response_conn, :"rss+xml")
    assert body =~ "<title>Fairbooru watched images</title>"
    assert body =~ "<title>Image ##{visible.id}</title>"
    assert body =~ "<link>#{PhilomenaWeb.Endpoint.url()}/images/#{visible.id}</link>"
    refute body =~ "Image ##{private.id}"
  end

  test "an active viewer grant is independent of publication, bans and forced filters" do
    user = confirmed_user_fixture()
    user = Repo.update!(Ecto.Changeset.change(user, google_subject: "synthetic-reader"))
    actor = %Actor{ip: nil, user: user, workspace_subject: "synthetic-reader"}
    private = image_fixture(tags: "restricted")
    public = image_fixture(visibility: "public")
    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: ["view_private"]}) end)
    assert {:ok, %Image{}} = Archive.fetch(actor, private.id)
    Req.Test.expect(Grants, fn conn -> Req.Test.json(conn, %{grants: []}) end)
    assert {:error, :not_found} = Archive.fetch(actor, private.id)
    assert {:ok, %Image{}} = Archive.fetch(actor, public.id)
    assert {:error, :not_found} = Archive.fetch(%{actor | ban: %{}}, private.id)

    filter =
      Repo.insert!(%Filter{
        name: "Suppressed",
        system: true,
        hidden_tag_ids: Enum.map(private.tags, & &1.id)
      })

    filtered_user = Repo.update!(Ecto.Changeset.change(user, forced_filter_id: filter.id))
    assert {:error, :not_found} = Archive.fetch(%{actor | user: filtered_user}, private.id)
  end
end
