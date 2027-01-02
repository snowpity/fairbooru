defmodule PhilomenaWeb.ArchiveBatchController do
  use PhilomenaWeb, :controller
  alias Philomena.Images.Bulk
  alias PhilomenaMedia.Upload

  def create(conn, params), do: respond(conn, Bulk.create(conn.assigns.actor, params))
  def show(conn, %{"id" => id}), do: respond(conn, Bulk.show(conn.assigns.actor, id))

  def choices(conn, %{"id" => id} = params),
    do: respond(conn, Bulk.choices(conn.assigns.actor, id, params))

  def tag(conn, %{"id" => id, "item_id" => item} = params),
    do: respond(conn, Bulk.tag(conn.assigns.actor, id, item, params))

  def upload(conn, %{"id" => id, "item_id" => item} = params) do
    respond(conn, Bulk.upload(conn.assigns.actor, id, item, params, Upload.cast(params, "file")))
  end

  defp respond(conn, {:ok, data}), do: json(conn, data)

  defp respond(conn, {:error, reason}) do
    {status, message} = error(reason)
    conn |> put_status(status) |> json(%{error: message})
  end

  defp error(:not_found), do: {404, "Batch or file unavailable."}
  defp error(:rate_limited), do: {429, "Wait a moment and retry this file."}

  defp error(:conflict),
    do:
      {409,
       "The file, permissions or matching artwork changed. Refresh this batch and review the choice."}

  defp error(:tag),
    do: {422, "Enter one ordinary tag, up to 100 characters. Choose the rating separately."}

  defp error(:rating), do: {422, "Choose a rating for this batch."}

  defp error(:manifest),
    do:
      {422,
       "Check the names, ratings and reuse permission. Use up to 1,000 distinct files with unique names."}

  defp error(:invalid),
    do: {422, "File not accepted. Check the format, size, duplicate status and tags."}

  defp error(_), do: {403, "Sign in with current upload permission and try again."}
end
