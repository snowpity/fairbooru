defmodule PhilomenaWeb.ArchiveAssetView do
  @moduledoc false

  alias Philomena.Images.{Asset, Image}
  alias PhilomenaWeb.ArchivePaths

  # A build that reads metadata and then downloads the file must get the
  # same version, even if the asset changes between those two requests.
  def put_asset(data, conn, %Image{asset: %Asset{} = asset, asset_version: version}, api)
      when api in [:developer, :v1] do
    path = "/api/#{api}/assets/#{asset.id}/download?v=#{version}"

    Map.put(data, :asset, %{
      id: asset.id,
      name: asset.name,
      version: version,
      download: ArchivePaths.path(conn, path)
    })
  end

  def put_asset(data, _, %Image{asset_id: nil}, _), do: data
end
