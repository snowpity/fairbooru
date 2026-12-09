defmodule Philomena.Workspace.LoginState do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:digest, :binary, autogenerate: false}
  schema "workspace_login_states" do
    field :expires_at, :integer
  end
end
