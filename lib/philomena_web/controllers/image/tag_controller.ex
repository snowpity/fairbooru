defmodule PhilomenaWeb.Image.TagController do
  use PhilomenaWeb, :controller

  alias Philomena.Images
  alias PhilomenaWeb.RateLimitedResponse

  action_fallback PhilomenaWeb.FallbackController

  plug PhilomenaWeb.CaptchaPlug
  plug PhilomenaWeb.CheckCaptchaPlug

  def update(conn, params) do
    case Images.update_image_tags(conn.assigns.actor, params["image_id"], params["image"]) do
      {:ok, _id} ->
        send_resp(conn, :no_content, "")

      {:error, :invalid} ->
        send_resp(conn, :unprocessable_entity, "Invalid tag edit.")

      {:error, :rate_limited} ->
        RateLimitedResponse.call(
          conn,
          "Too many tags changed. Change fewer tags or try again later."
        )

      error ->
        error
    end
  end
end
