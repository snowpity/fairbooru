defmodule Philomena.UsersTotpConcurrencyTest do
  use Philomena.ConcurrentDataCase

  import Philomena.TotpHelpers
  import Philomena.UsersFixtures

  alias Philomena.Users

  test "competing logins can consume a time step only once" do
    user = totp_user_fixture()
    token = valid_totp_code(user)
    [accepted] = race(user, [token, token])

    stored = Repo.reload!(user)
    assert stored.consumed_timestep == accepted.consumed_timestep

    assert NimbleTOTP.valid?(Users.User.binary_totp_secret(user), token,
             time: stored.consumed_timestep * 30
           )
  end

  test "competing logins cannot consume one backup code twice or restore another code" do
    {:ok, user} = Users.edit_totp(confirmed_user_fixture())

    {:ok, user, [first, second | _]} =
      Users.update_totp(user, %{
        "user" => %{
          "current_password" => valid_user_password(),
          "twofactor_token" => valid_totp_code(user)
        }
      })

    assert length(race(user, [first, first, second, second])) == 2
    assert length(Repo.reload!(user).otp_backup_codes) == 8

    for code <- [first, second] do
      assert {:error, _} = consume(user, code)
    end
  end

  defp race(user, tokens) do
    tasks = Enum.map(tokens, fn token -> fn -> consume(user, token) end end)
    results = concurrently(tasks)

    for {:error, changeset} <- results do
      assert %{twofactor_token: ["Invalid token"]} = errors_on(changeset)
    end

    for {:ok, accepted} <- results, do: accepted
  end

  defp consume(user, token) do
    Users.create_session_totp(user, %{"user" => %{"twofactor_token" => token}})
  end
end
