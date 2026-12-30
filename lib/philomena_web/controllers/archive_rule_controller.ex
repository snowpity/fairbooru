defmodule PhilomenaWeb.ArchiveRuleController do
  use PhilomenaWeb, :controller

  alias Philomena.Rules
  alias PhilomenaWeb.{LayoutView, RuleView}

  plug :put_view, RuleView

  def index(conn, _params) do
    rules = Rules.list_public_rules()
    last_updated = rules |> Enum.map(& &1.updated_at) |> Enum.max(DateTime, fn -> nil end)

    render(conn, "index.html",
      public_only: true,
      rules: rules,
      last_updated_at: last_updated,
      layout: {LayoutView, "archive.html"}
    )
  end

  def show(conn, %{"id" => position}) do
    case Rules.fetch_public_rule(position) do
      {:ok, rule} ->
        render(conn, "show.html",
          public_only: true,
          rule: rule,
          layout: {LayoutView, "archive.html"}
        )

      {:error, :not_found} ->
        PhilomenaWeb.ArchiveAccessPage.respond(conn, 404, "", :missing)
    end
  end
end
