defmodule Philomena.ConcurrentDataCase do
  @moduledoc """
  Test case and helpers for tests that deliberately run database operations in
  parallel.

  Concurrent tests commit writes through independent pool checkouts. They run
  synchronously and truncate all application tables, resetting identity sequences,
  after each test.
  """

  use ExUnit.CaseTemplate

  @skip_tables ~w(schema_migrations)

  using do
    quote do
      use ExUnit.Case, async: false
      alias Philomena.Repo
      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Philomena.DataCase
      import Philomena.ConcurrentDataCase
    end
  end

  alias Ecto.Adapters.SQL.Sandbox
  alias Philomena.Repo

  setup do
    Sandbox.mode(Repo, :auto)

    %Philomena.Filters.Filter{name: "Default", system: true}
    |> Philomena.Filters.Filter.changeset(nil)
    |> Repo.insert!()

    on_exit(fn ->
      try do
        truncate!()
      after
        Sandbox.mode(Repo, :manual)
      end
    end)

    :ok
  end

  @doc """
  Removes committed test data.
  """
  def truncate! do
    %{rows: [tables]} =
      Repo.query!(
        """
        SELECT string_agg(format('%I.%I', schemaname, tablename), ', ') FROM pg_tables
        WHERE schemaname = 'public'
        AND tablename <> ALL($1)
        """,
        [@skip_tables]
      )

    Repo.query!("TRUNCATE #{tables} CASCADE")

    :ok
  end

  @doc """
  Runs zero-argument functions concurrently, releasing all workers together.

  Workers use independent database checkouts. All workers are stopped before
  returning, including when a worker fails or times out, so cleanup cannot race
  with outstanding writes.

  Can only be used from a test process, not from a worker or `setup_all`.
  Results are returned in input order.
  """
  def concurrently(functions, timeout \\ 10_000) when is_list(functions) do
    do_concurrently(functions, [], timeout)
  end

  @doc """
  Runs concurrent functions that use named `Req.Test` stubs.

  `Req.Test.allow/3` shares each test-process stub with the spawned workers.
  """
  def concurrently_with_req_test(functions, servers, timeout \\ 10_000)
      when is_list(functions) and is_list(servers) do
    do_concurrently(functions, servers, timeout)
  end

  defp do_concurrently(functions, req_test_servers, timeout) do
    supervisor = start_supervised!(Task.Supervisor, id: ConcurrentDataCaseSupervisor)
    owner = self()

    tasks =
      Enum.map(functions, fn function ->
        Task.Supervisor.async_nolink(supervisor, fn ->
          receive do
            :go -> function.()
          end
        end)
      end)

    Enum.each(tasks, fn task ->
      Enum.each(req_test_servers, &Req.Test.allow(&1, owner, task.pid))
    end)

    try do
      tasks
      |> Enum.shuffle()
      |> Enum.each(&send(&1.pid, :go))

      Enum.map(tasks, &Task.await(&1, timeout))
    after
      Enum.each(tasks, &Task.shutdown(&1, :brutal_kill))
      stop_supervised!(ConcurrentDataCaseSupervisor)
    end
  end
end
