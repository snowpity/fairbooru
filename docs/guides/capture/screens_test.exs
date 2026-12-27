defmodule Fairbooru.GuideScreens do
  use PhilomenaWeb.ConnCase, async: false
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures
  alias Philomena.Archive.Grants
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

    image =
      image_fixture(
        id: 42,
        visibility: "private",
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

    File.mkdir_p!("_build/guide-pages")
    save(conn, "/sessions/new", "sign-in")
    save(conn, "/invitations/accept", "accept")
    save(lead, "/images/new", "upload")
    save(developer, "/account/developer", "developer-key")
    save(lead, "/images/#{image.id}", "download")
    save(lead, "/images?q=moon&scope=all", "captions")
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

  defp save(conn, path, name) do
    html = conn |> get(path) |> html_response(200)
    refute html =~ "fbdev_"
    File.write!("_build/guide-pages/#{name}.html", html)
  end
end
