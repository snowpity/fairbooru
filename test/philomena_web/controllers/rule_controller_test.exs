defmodule PhilomenaWeb.RuleControllerTest do
  use PhilomenaWeb.ConnCase, async: true
  @endpoint PhilomenaWeb.Endpoint

  import Philomena.ImagesFixtures
  import Philomena.RulesFixtures
  import Philomena.UsersFixtures

  alias Philomena.{Repo, Rules, Users}
  alias Philomena.Rules.Rule

  defp workspace_admin(conn) do
    admin = admin_user_fixture()
    subject = "synthetic-rule-reader-#{admin.id}"
    {:ok, user} = Users.bind_workspace_subject(admin.id, subject)

    init_test_session(conn, %{
      workspace_session: %{
        token: Users.generate_workspace_session_token(user),
        subject: subject,
        domain: "workspace.example.test",
        expires_at: System.system_time(:second) + 60
      }
    })
  end

  test "public cards and details share the archive layout without resolving embedded art", %{
    conn: conn
  } do
    image = image_fixture(tags: "secret-art-label")

    original =
      rule_fixture(%{name: "Public posting rules", description: "Old text not for this page"})

    assert {:ok, [rule, _]} =
             Rules.update_rule(
               Philomena.AttributionFixtures.actor(admin_user_fixture()),
               original.position,
               %{description: "See >>#{image.id}p", example: "<b>Text only</b>"}
             )

    internal = rule_fixture(%{name: "Unpublished rule", internal: true})
    hidden = rule_fixture(%{name: "Hidden rule", hidden: true})

    for reader <- [conn, workspace_admin(conn)], path <- ["/rules", "/rules/#{rule.position}"] do
      rendered = get(reader, path)
      html = html_response(rendered, 200)
      assert get_resp_header(rendered, "cache-control") == ["private, no-store"]
      assert html =~ "Public posting rules"
      assert html =~ "&lt;b&gt;Text only&lt;/b&gt;"
      assert html =~ ~s(aria-label="Archive sections")
      refute html =~ "secret-art-label"
      refute html =~ "/img/"
      refute html =~ "/images/#{image.id}"
      refute html =~ "Unpublished rule"
      refute html =~ "Hidden rule"
      refute html =~ "Revision History"
      refute html =~ "Old text not for this page"
      refute html =~ "Create New Rule"
      refute html =~ "Edit Rule"
      refute html =~ "js-interaction-cache"
    end

    for reader <- [conn, workspace_admin(conn)],
        position <- [internal.position, hidden.position, "not-a-position", "99999999"] do
      assert response(get(reader, "/rules/#{position}"), 404) == ""
    end
  end

  test "the existing rule directory renders an empty state and orders visible cards by position",
       %{conn: conn} do
    assert html_response(get(conn, "/rules"), 200) =~ "Site Rules"
    rule_fixture(%{position: 21, name: "Second posted rule"})
    rule_fixture(%{position: 20, name: "First posted rule"})
    assert html_response(get(conn, "/rules"), 200) =~ ~r/First posted rule.*Second posted rule/s
  end

  test "rule forms, writes and history do not become archive routes, even for a bound local admin",
       %{conn: conn} do
    rule = rule_fixture()
    payload = %{"rule" => %{"name" => "Unapproved change"}}
    admin = workspace_admin(conn)
    assert get(admin, "/rules").assigns.workspace_authenticated?

    for reader <- [conn, admin] do
      assert response(get(reader, "/rules/new"), 404) == ""
      assert response(post(reader, "/rules", payload), 404) == ""
      assert response(get(reader, "/rules/#{rule.position}/edit"), 404) == ""
      assert response(get(reader, "/rules/#{rule.position}/history"), 404) == ""
      assert response(put(reader, "/rules/#{rule.position}", payload), 404) == ""
      assert response(patch(reader, "/rules/#{rule.position}", payload), 404) == ""
    end

    assert Repo.aggregate(Rule, :count) == 1
    assert Repo.reload!(rule).name == rule.name
  end
end
