defmodule PhilomenaWeb.Api.Json.ImageControllerTest do
  use PhilomenaWeb.ConnCase, async: true

  import Philomena.ImagesFixtures
  import Philomena.UsersFixtures

  alias Philomena.Multi
  alias Philomena.ImageFaves
  alias Philomena.Images.Image
  alias Philomena.Repo

  describe "GET /api/v1/json/images/:id" do
    test "shows an image with the full representation set", %{conn: conn} do
      image =
        image_fixture(
          visibility: "public",
          sources: ["https://example.com/art/1", "https://example.com/art/2"]
        )

      origin = PhilomenaWeb.Endpoint.url()
      [tag] = image.tags

      conn = get(conn, ~p"/api/v1/json/images/#{image.id}")

      %{year: year, month: month, day: day} = image.created_at

      assert json_response(conn, 200) == %{
               "interactions" => [],
               "image" => %{
                 "id" => image.id,
                 "created_at" => DateTime.to_iso8601(image.created_at),
                 "updated_at" => DateTime.to_iso8601(image.updated_at),
                 "first_seen_at" => DateTime.to_iso8601(image.first_seen_at),
                 "width" => 100,
                 "height" => 100,
                 "mime_type" => "image/png",
                 "size" => 1024,
                 "orig_size" => 1024,
                 "duration" => 0.0,
                 "animated" => false,
                 "format" => "png",
                 "aspect_ratio" => 1.0,
                 "name" => "test.png",
                 "sha512_hash" => image.image_sha512_hash,
                 "orig_sha512_hash" => image.image_orig_sha512_hash,
                 "visibility" => "public",
                 "tags" => ["[public]", "safe"],
                 "tag_ids" => [tag.id],
                 "tag_count" => 1,
                 "uploader" => nil,
                 "uploader_id" => nil,
                 "wilson_score" => 0,
                 "intensities" => nil,
                 "score" => 0,
                 "upvotes" => 0,
                 "downvotes" => 0,
                 "faves" => 0,
                 "hides" => 0,
                 "comment_count" => 0,
                 "description" => "",
                 "source_url" => "https://example.com/art/1",
                 "source_urls" => [
                   "https://example.com/art/1",
                   "https://example.com/art/2"
                 ],
                 "view_url" => "#{origin}/img/view/#{year}/#{month}/#{day}/#{image.id}__safe.png",
                 "representations" => %{
                   "thumb_tiny" =>
                     "#{origin}/img/#{year}/#{month}/#{day}/#{image.id}/thumb_tiny.png",
                   "thumb_small" => "#{origin}/img/#{year}/#{month}/#{day}/#{image.id}/full.png",
                   "thumb" => "#{origin}/img/#{year}/#{month}/#{day}/#{image.id}/full.png",
                   "small" => "#{origin}/img/#{year}/#{month}/#{day}/#{image.id}/full.png",
                   "medium" => "#{origin}/img/#{year}/#{month}/#{day}/#{image.id}/full.png",
                   "large" => "#{origin}/img/#{year}/#{month}/#{day}/#{image.id}/full.png",
                   "tall" => "#{origin}/img/#{year}/#{month}/#{day}/#{image.id}/full.png",
                   "full" => "#{origin}/img/view/#{year}/#{month}/#{day}/#{image.id}.png"
                 },
                 "spoilered" => false,
                 "thumbnails_generated" => true,
                 "processed" => true,
                 "deletion_reason" => nil,
                 "duplicate_of" => nil,
                 "hidden_from_users" => false
               }
             }
    end

    test "attributes the uploader unless the image is anonymous", %{conn: conn} do
      user = confirmed_user_fixture()
      image = image_fixture(visibility: "public", user_id: user.id)
      anonymous_image = image_fixture(visibility: "public", user_id: user.id, anonymous: true)

      conn1 = get(conn, ~p"/api/v1/json/images/#{image.id}")
      body = json_response(conn1, 200)
      assert body["image"]["uploader"] == user.name
      assert body["image"]["uploader_id"] == user.id

      conn2 = get(conn, ~p"/api/v1/json/images/#{anonymous_image.id}")
      body = json_response(conn2, 200)
      assert body["image"]["uploader"] == nil
      assert body["image"]["uploader_id"] == nil
    end

    test "does not disclose a hidden image or its deletion reason", %{conn: conn} do
      image =
        image_fixture(visibility: "public", hidden_from_users: true, deletion_reason: "Rule #0")

      conn = get(conn, ~p"/api/v1/json/images/#{image.id}")

      assert json_response(conn, 404) == %{"error" => "Not found"}
    end

    test "does not disclose a duplicate target",
         %{conn: conn} do
      target = image_fixture()

      image =
        image_fixture(
          hidden_from_users: true,
          deletion_reason: "Duplicate",
          duplicate_id: target.id
        )

      conn = get(conn, ~p"/api/v1/json/images/#{image.id}")

      assert json_response(conn, 404) == %{"error" => "Not found"}
    end

    test "returns the user's interactions with the image for an API key", %{conn: conn} do
      user = confirmed_user_fixture()
      image = image_fixture(visibility: "public")

      {:ok, _} =
        Multi.new()
        |> ImageFaves.put_fave_for_loaded_image(image, user)
        |> Multi.transact()

      conn = get(conn, ~p"/api/v1/json/images/#{image.id}?key=#{user.authentication_token}")

      assert %{"interactions" => interactions, "image" => %{"faves" => 1}} =
               json_response(conn, 200)

      assert interactions == [
               %{
                 "image_id" => image.id,
                 "user_id" => user.id,
                 "interaction_type" => "faved",
                 "value" => ""
               }
             ]
    end

    test "returns 404 for an unknown id", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/json/images/#{0}")

      assert json_response(conn, 404) == %{"error" => "Not found"}
    end

    test "returns 404 for a non-integer id", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/json/images/not-a-number")

      assert json_response(conn, 404) == %{"error" => "Not found"}
    end
  end

  describe "POST /api/v1/json/images" do
    test "even a local administrator's key cannot create; malformed input is equally forbidden",
         %{conn: conn} do
      admin = admin_user_fixture()

      for params <- [
            %{},
            %{"key" => admin.authentication_token, "image" => %{"image" => png_upload()}}
          ] do
        denied = PhilomenaWeb.Api.Json.ImageController.create(conn, params)
        assert response(denied, 403) == ""
      end

      refute Repo.exists?(Image)
    end
  end
end
