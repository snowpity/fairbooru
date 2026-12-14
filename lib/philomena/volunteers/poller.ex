defmodule Philomena.Volunteers.Poller do
  @moduledoc false
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    send(self(), :poll)
    {:ok, nil}
  end

  @impl true
  def handle_info(:poll, nil) do
    delay = if Philomena.Volunteers.process_invitation() == :ok, do: 1_000, else: 15_000
    Process.send_after(self(), :poll, delay)
    {:noreply, nil}
  end
end
