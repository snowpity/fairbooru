defmodule PhilomenaWeb.Image.TagControllerTest do
  use PhilomenaWeb.ConnCase, async: false

  @moduletag :search

  import Ecto.Query
  import Philomena.AttributionFixtures
  import Philomena.ImagesFixtures
  import Philomena.TagsFixtures

  alias PhilomenaQuery.Search
  alias Philomena.TagChanges.TagChange
  alias Philomena.Tags.Tag
  alias Philomena.Repo

  setup do
    # The successful update actions re-render the image's _tags.html.slime
    # partial, whose quick tag table queries the tags index
    # (TagView.lookup_quick_tags/1). Without the index the render 500s.
    Search.clear_index!(Tag)

    # Valkey tag-change counters (rltcn:/rltcr:, 50 per 10 min) are scoped to the
    # acting identity - `u:<user_id>` for a logged-in user, `i:<ip>` for an
    # anonymous visitor - and are not rolled back by the SQL sandbox. The
    # logged-in tests below each register a fresh user, so their `u:` bucket
    # starts empty; the anonymous tests use put_unique_ip/1 for a fresh `i:`
    # bucket. This clears the anonymous `i:127.0.0.1` bucket (the default
    # ConnTest IP) defensively so accumulated counts can't trip check_limits.
    reset_tag_change_limits(ip: "127.0.0.1")
    :ok
  end

  defp tag_names(image) do
    image |> Repo.preload(:tags, force: true) |> Map.fetch!(:tags) |> Enum.map(& &1.name)
  end

  test "a local session cannot edit tags through the inherited route", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    image = image_fixture()

    conn =
      patch(conn, ~p"/images/#{image}/tags", %{
        "image" => %{
          "old_tag_input" => "safe",
          "tag_input" => "safe, added test tag, other added tag"
        }
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    assert tag_names(image) == ["safe"]
    refute Repo.exists?(from tc in TagChange, where: tc.image_id == ^image.id)
  end

  test "a local session cannot remove an implied tag through the inherited route", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    implied_tag = tag_fixture(name: "implied tag")
    source_tag = tag_fixture(name: "source tag")

    source_tag =
      source_tag
      |> Repo.preload(:implied_tags)
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_assoc(:implied_tags, [implied_tag])
      |> Repo.update!()

    image = image_fixture(tags: "safe, #{source_tag.name}, #{implied_tag.name}")

    conn =
      patch(conn, ~p"/images/#{image}/tags", %{
        "image" => %{
          "old_tag_input" => "safe, #{source_tag.name}, #{implied_tag.name}",
          "tag_input" => "safe, #{source_tag.name}, replacement tag"
        }
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    assert Enum.sort(tag_names(image)) == ["implied tag", "safe", source_tag.name]
  end

  test "a local session cannot add an oc tag through the inherited route", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    oc_tag = tag_fixture(name: "oc")
    image = image_fixture()

    conn =
      patch(conn, ~p"/images/#{image}/tags", %{
        "image" => %{
          "old_tag_input" => "safe",
          "tag_input" => "safe, #{oc_tag.name}:test character"
        }
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    assert tag_names(image) == ["safe"]
    refute Repo.exists?(from tag in Tag, where: tag.name == "oc:test character")
  end

  test "PUT does not provide a local-login tag-edit bypass", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    image = image_fixture()

    conn =
      put(conn, ~p"/images/#{image}/tags", %{
        "image" => %{
          "old_tag_input" => "safe",
          "tag_input" => "safe, added test tag, other added tag"
        }
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    assert tag_names(image) == ["safe"]
  end

  test "anonymous requests cannot edit tags", %{conn: conn} do
    image = image_fixture()

    conn =
      conn
      |> put_unique_ip()
      |> patch(~p"/images/#{image}/tags", %{
        "image" => %{
          "old_tag_input" => "safe",
          "tag_input" => "safe, added test tag, other added tag"
        }
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    assert tag_names(image) == ["safe"]
    refute Repo.exists?(from tc in TagChange, where: tc.image_id == ^image.id)
  end

  test "a no-op tag request still requires the Workspace edit grant", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    image = image_fixture()

    conn =
      patch(conn, ~p"/images/#{image}/tags", %{
        "image" => %{"old_tag_input" => "safe", "tag_input" => "safe"}
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    assert tag_names(image) == ["safe"]
    refute Repo.exists?(from tc in TagChange, where: tc.image_id == ^image.id)
  end

  test "a local session cannot use validation errors to probe tag state",
       %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    image = image_fixture()

    conn =
      patch(conn, ~p"/images/#{image}/tags", %{
        "image" => %{"old_tag_input" => "safe", "tag_input" => "safe, one more"}
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
    assert tag_names(image) == ["safe"]
    refute Repo.exists?(from tc in TagChange, where: tc.image_id == ^image.id)
  end

  test "PATCH on an image with tag editing disabled redirects with the authorization flash",
       %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    image = image_fixture(tag_editing_allowed: false)

    conn =
      patch(conn, ~p"/images/#{image}/tags", %{
        "image" => %{"old_tag_input" => "safe", "tag_input" => "safe, a, b"}
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."
  end

  test "a local session is denied before rate-limit details are exposed", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    image = image_fixture()

    conn =
      conn
      |> put_req_header("referer", ~p"/images/#{image}")
      |> patch(~p"/images/#{image}/tags", %{
        "image" => %{
          "old_tag_input" => "safe",
          "tag_input" => "safe, added test tag, other added tag"
        }
      })

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "You can't access that page."

    # check_limits rolls the whole transaction back, so no tags were changed.
    assert tag_names(image) == ["safe"]
  end

  test "an AJAX local session is forbidden from editing tags", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    image = image_fixture()

    conn =
      conn
      |> put_req_header("x-requested-with", "XMLHttpRequest")
      |> patch(~p"/images/#{image}/tags", %{
        "image" => %{
          "old_tag_input" => "safe",
          "tag_input" => "safe, added test tag, other added tag"
        }
      })

    assert response(conn, 403) == "You can't access that page."

    assert tag_names(image) == ["safe"]
  end

  test "PATCH as a banned user redirects with the ban flash", %{conn: conn} do
    %{conn: conn} = register_and_log_in_banned_user(%{conn: conn})

    conn = patch(conn, ~p"/images/999999999/tags", %{"image" => %{}})

    assert redirected_to(conn) == "/"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "You are currently banned"
  end
end
