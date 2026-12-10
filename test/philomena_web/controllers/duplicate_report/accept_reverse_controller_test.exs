defmodule PhilomenaWeb.DuplicateReport.AcceptReverseControllerTest do
  use PhilomenaWeb.ConnCase, async: true

  # Reverse duplicate merges have no archive grant and remain unavailable to website actors.

  import Philomena.ImagesFixtures
  import Philomena.DuplicateReportsFixtures

  alias Philomena.DuplicateReports.DuplicateReport
  alias Philomena.Images.Image
  alias Philomena.Repo

  describe "POST /duplicate_reports/:duplicate_report_id/accept_reverse" do
    test "is rejected for anonymous users", %{conn: conn} do
      source = image_fixture()
      target = image_fixture()
      dr = duplicate_report_fixture(source, target)

      conn = post(conn, ~p"/duplicate_reports/#{dr}/accept_reverse")

      assert redirected_to(conn) == ~p"/sessions/new"
    end

    test "is rejected for regular users", %{conn: conn} do
      conn = log_in_user(conn, Philomena.UsersFixtures.confirmed_user_fixture())
      source = image_fixture()
      target = image_fixture()
      dr = duplicate_report_fixture(source, target)

      conn = post(conn, ~p"/duplicate_reports/#{dr}/accept_reverse")

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "can't access"
    end

    test "a moderator cannot reverse-merge without an archive grant", %{conn: conn} do
      %{conn: conn} = register_and_log_in_moderator(%{conn: conn})
      source = image_fixture(visibility: "public")
      target = image_fixture(visibility: "public")
      dr = duplicate_report_fixture(source, target)

      conn = post(conn, ~p"/duplicate_reports/#{dr}/accept_reverse")

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "can't access"

      dr = Repo.get!(DuplicateReport, dr.id)
      assert dr.state == "open"

      target = Repo.get!(Image, target.id)
      refute target.hidden_from_users
      assert is_nil(target.duplicate_id)
    end

    test "an unknown report id takes the not-found redirect", %{conn: conn} do
      %{conn: conn} = register_and_log_in_moderator(%{conn: conn})

      conn = post(conn, ~p"/duplicate_reports/#{123_456_789}/accept_reverse")

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Couldn't find"
    end

    test "a non-integer report id redirects with the not-found flash", %{conn: conn} do
      %{conn: conn} = register_and_log_in_moderator(%{conn: conn})

      conn = post(conn, ~p"/duplicate_reports/not-an-integer/accept_reverse")

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Couldn't find"
    end
  end
end
