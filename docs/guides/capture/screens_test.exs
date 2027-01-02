defmodule Fairbooru.GuideScreens do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures
  alias Philomena.Archive.Grants
  alias Philomena.Images.{Asset, ImportCredit}
  alias Philomena.Repo
  alias Philomena.Users

  test "render the handout examples from isolated archive fixtures", %{conn: conn} do
    :test = Mix.env()
    old = Application.get_env(:philomena, :art_access, false)
    Application.put_env(:philomena, :art_access, true)
    on_exit(fn -> Application.put_env(:philomena, :art_access, old) end)

    Req.Test.stub(Grants, fn request ->
      grants =
        case request.request_path do
          "/internal/fairbooru/v2/grants/resolve" ->
            ~w(view_private create_asset edit_tags publish_asset delete_asset)

          "/internal/fairbooru/v2/developers/resolve" ->
            ~w(view_private)
        end

      Req.Test.json(request, %{active: true, grants: grants, version: 1})
    end)

    actor = workspace_actor(confirmed_user_fixture())
    lead = session(conn, actor, :workspace)
    developer = session(conn, actor, :developer)

    File.mkdir_p!("_build/guide-pages")
    credit = preview_import(lead)

    image =
      image_fixture(
        id: 42,
        visibility: "private",
        import_credit: credit,
        description: "Moon poster for the event website.",
        tags: "safe, artist:sample, oc:moonbeam, moon, poster"
      )

    # Give the shared tags a different visible count from the character tag.
    image_fixture(
      id: 43,
      visibility: "public",
      tags:
        "safe, artist:sample, moon, stars, oc:summer night, oc:morning glow, pony, pegasus, painting, landscape, clouds, sky, sunset"
    )

    save(conn, "/sessions/new", "sign-in")

    save(
      put_req_header(conn, "accept", "text/html"),
      "/account/developer",
      "developer-sign-in",
      403
    )

    save(conn, "/invitations/accept", "accept")
    save(lead, "/images/new", "upload")
    save(developer, "/account/developer", "developer-key")
    save(lead, "/images/#{image.id}", "download")
    save(lead, "/images?q=moon&scope=all", "captions")
    save(lead, "/tags?scope=all", "directory")

    for id <- 100..199 do
      image_fixture(id: id, visibility: "public", tags: "safe, moon, poster")
    end

    save(lead, "/images?q=moon&scope=all", "browse")
    save(lead, "/images?q=moon&scope=all&per_page=10&page=6", "jump")

    save(lead, "/images/bulk", "bulk")
    original = image_fixture(id: 210, visibility: "public", tags: "safe, site-2027, poster")

    asset =
      Repo.insert!(%Asset{
        id: original.id,
        name: "moon-poster",
        owner_id: actor.user.id,
        public_id: original.id
      })

    Repo.update!(Ecto.Changeset.change(original, asset_id: asset.id))

    replacement =
      image_fixture(
        id: 211,
        visibility: "private",
        asset_id: asset.id,
        asset_version: 2,
        review_state: "needs_tagging",
        tags: "safe, site-2027"
      )

    Repo.update!(Ecto.Changeset.change(asset, latest_id: replacement.id))
    save(lead, "/images/#{replacement.id}", "review")
  end

  defp preview_import(conn) do
    credit = %ImportCredit{
      provider: "derpibooru",
      post_url: "https://derpibooru.org/images/900000000",
      artists: ["sample"],
      sources: ["https://artist.example.test/moon"]
    }

    Req.Test.stub(PhilomenaProxy.Http, fn
      %{host: "derpibooru.org", request_path: "/api/v1/json/images/900000000"} = request ->
        image = %{
          id: 900_000_000,
          hidden_from_users: false,
          spoilered: false,
          processed: true,
          thumbnails_generated: true,
          width: 320,
          height: 320,
          format: "png",
          tags: ~w(safe artist:sample oc:moonbeam moon poster),
          description: "Moon poster for the event website.",
          source_urls: credit.sources,
          representations: %{
            full: "https://derpicdn.net/img/view/2026/1/2/900000000.png",
            thumb: "https://derpicdn.net/img/2026/1/2/900000000/thumb.png"
          }
        }

        Req.Test.json(request, %{image: image})

      %{host: "derpicdn.net", request_path: "/img/2026/1/2/900000000/thumb.png"} = request ->
        request
        |> put_resp_content_type("image/png")
        |> send_resp(200, File.read!("docs/guides/capture/moon.png"))
    end)

    form = %{"import" => %{"url" => credit.post_url}}
    html = conn |> post("/images/import/preview", form) |> html_response(200)
    assert html =~ "artist:sample"
    assert html =~ "data:image/png"
    File.write!("_build/guide-pages/import.html", html)
    credit
  end

  defp session(conn, actor, kind) do
    init_test_session(conn, %{
      workspace_session: %{
        token: Users.generate_workspace_session_token(actor.user),
        subject: actor.workspace_subject,
        domain: "workspace.example.test",
        expires_at: System.system_time(:second) + 600,
        kind: kind,
        version: 1
      }
    })
  end

  defp save(conn, path, name, status \\ 200) do
    html = conn |> get(path) |> html_response(status)
    refute html =~ "fbdev_"
    File.write!("_build/guide-pages/#{name}.html", html)
  end
end
