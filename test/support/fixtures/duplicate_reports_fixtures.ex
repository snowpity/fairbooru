defmodule Philomena.DuplicateReportsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Philomena.DuplicateReports` context.
  """

  alias Philomena.DuplicateReports
  alias Philomena.AttributionFixtures
  alias Philomena.Repo

  @doc """
  Creates an open duplicate report claiming `source` duplicates `target`.

  `user` (default `nil`, i.e. anonymous) is recorded as the reporter via the
  controller-style attribution map. Both images are made public because the
  report workflow requires visible assets. Extra `attrs` are string-keyed the
  way the controller passes them (only `"reason"` is cast).
  """
  def duplicate_report_fixture(source, target, user \\ nil, attrs \\ %{}) do
    attrs = Enum.into(attrs, %{"reason" => "These look identical"})
    source = make_public(source)
    target = make_public(target)

    {:ok, duplicate_report} =
      DuplicateReports.create_duplicate_report(
        AttributionFixtures.actor(user),
        source.id,
        target.id,
        attrs
      )

    duplicate_report
  end

  defp make_public(image) do
    image
    |> Ecto.Changeset.change(visibility: "public")
    |> Repo.update!()
  end
end
