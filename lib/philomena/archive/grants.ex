defmodule Philomena.Archive.Grants do
  @moduledoc """
  Janny capabilities for verified website actors. Public operations do not call this
  module. A successful decision belongs to the calling operation, never the session.
  """

  alias Philomena.Attribution.Actor
  alias Philomena.Users.User
  alias Philomena.Archive.Janny

  @issuer "https://accounts.google.com"
  @path "/internal/fairbooru/v1/grants/resolve"
  @actions ~w(view_private create_asset edit_tags publish_asset delete_asset)a
  @grants Enum.map(@actions, &Atom.to_string/1)
  @type grant :: :view_private | :create_asset | :edit_tags | :publish_asset | :delete_asset
  @type grants :: [grant()]

  @spec allowed?(Actor.t(), grant()) :: boolean()
  def allowed?(%Actor{} = actor, grant) when grant in @actions,
    do: grant in for_operation(actor)

  def allowed?(%Actor{}, _grant), do: false

  @doc "Resolve all grants once for this operation. Unverified actors and failures have no grants."
  @spec for_operation(Actor.t()) :: grants()
  def for_operation(
        %Actor{
          user: %User{confirmed_at: confirmed, deleted_at: nil, locked_at: nil},
          ban: nil
        } = actor
      )
      when not is_nil(confirmed) do
    cond do
      Janny.enabled?() -> current_grants(actor)
      Janny.staging_leads?() -> lead_grants(actor)
      true -> workspace_grants(actor)
    end
  end

  def for_operation(%Actor{}), do: []

  # Developer reads never authorize searches over filenames or file hashes.
  def internal_search?(%Actor{archive_access: %{kind: kind}})
      when kind in [:developer, :developer_key], do: false

  def internal_search?(actor), do: allowed?(actor, :view_private)

  defp lead_grants(%Actor{archive_access: %{kind: :workspace}} = actor), do: current_grants(actor)
  defp lead_grants(_), do: []

  defp current_grants(%Actor{
         user: %User{id: id, google_subject: sub},
         workspace_subject: proof,
         archive_access: %{user_id: id, kind: kind, subject: sub, grants: [:view_private]}
       })
       when is_binary(sub) and is_integer(id) and
              ((kind == :developer and proof == sub) or (kind == :developer_key and is_nil(proof))),
       do: [:view_private]

  defp current_grants(%Actor{
         user: %User{id: id, google_subject: sub},
         workspace_subject: sub,
         archive_access: %{user_id: id, kind: :workspace, subject: sub, grants: grants}
       })
       when is_binary(sub) and is_integer(id), do: grants

  defp current_grants(%Actor{
         user: %User{id: id, google_subject: nil, role: "user"},
         workspace_subject: nil,
         archive_access: %{user_id: id, kind: :volunteer, grants: grants}
       })
       when is_integer(id), do: grants

  defp current_grants(_), do: []

  defp workspace_grants(%Actor{user: %User{google_subject: sub}, workspace_subject: sub})
       when is_binary(sub) and byte_size(sub) in 1..255 do
    with {:ok, %{status: 200} = response} <- Janny.post(@path, %{issuer: @issuer, subject: sub}),
         {:ok, %{"grants" => grants} = body} when map_size(body) == 1 and is_list(grants) <-
           Janny.decode(response),
         true <- Enum.all?(grants, &(&1 in @grants)) do
      grants |> Enum.map(&String.to_existing_atom/1) |> Enum.uniq()
    else
      _ -> []
    end
  end

  defp workspace_grants(_), do: []
end
