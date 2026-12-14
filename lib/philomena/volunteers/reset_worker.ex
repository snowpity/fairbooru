defmodule Philomena.Volunteers.ResetWorker do
  @moduledoc false

  def perform(request_id) do
    case Philomena.Volunteers.deliver_reset(request_id) do
      :ok -> :ok
      :error -> raise "Volunteer recovery delivery failed."
    end
  end
end
