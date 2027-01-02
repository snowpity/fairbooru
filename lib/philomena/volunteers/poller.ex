defmodule Philomena.Volunteers.Poller do
  @moduledoc false
  use GenServer

  alias Philomena.Archive.WorkspaceNotice

  @notice_interval :timer.minutes(1)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    send(self(), :poll)
    Process.send_after(self(), :workspace_notice, @notice_interval)
    {:ok, nil}
  end

  @impl true
  def handle_info(:poll, nil) do
    delay = if Philomena.Volunteers.process_invitation() == :ok, do: 1_000, else: 15_000
    Process.send_after(self(), :poll, delay)
    {:noreply, nil}
  end

  def handle_info(:workspace_notice, nil) do
    # Don't delay ordinary invitation claims while waiting for Janny or the relay.
    Process.send_after(self(), :workspace_notice, @notice_interval)
    Task.Supervisor.start_child(Philomena.AsyncEmailSupervisor, &WorkspaceNotice.process/0)
    {:noreply, nil}
  end
end
