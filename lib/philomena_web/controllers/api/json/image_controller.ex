defmodule PhilomenaWeb.Api.Json.ImageController do
  use PhilomenaWeb, :controller

  alias Philomena.Images
  alias Philomena.Interactions
  import PhilomenaWeb.Api.Json.NotFound

  def show(conn, %{"id" => id}) do
    case Images.show_api_image(conn.assigns.actor, id) do
      {:ok, image} ->
        interactions = Interactions.user_interactions(conn.assigns.actor, [image])

        render(conn, "show.json", image: image, interactions: interactions)

      {:error, _not_visible_or_missing} ->
        not_found(conn)
    end
  end

  def create(conn, _params), do: send_resp(conn, :forbidden, "")
end
