defmodule Hologram.Test.NestedRun do
  @moduledoc false

  # Runs test modules inside a test, so that tests that fail or crash and tests that run at the same
  # time can be shown. The modules are defined with register: false, which keeps them out of the outer
  # run. A test that uses it is async: false, as the ExUnit configuration is one for the whole VM.

  import ExUnit.Assertions
  import ExUnit.Callbacks
  import ExUnit.CaptureIO

  alias Hologram.Test.DatabaseBootstrap
  alias Hologram.Test.Databases

  # Two tests run at once, which tracing would prevent.
  @config [
    after_suite: [],
    exclude: [],
    failures_manifest_path: nil,
    formatters: [ExUnit.CLIFormatter],
    include: [],
    max_cases: 2,
    max_failures: :infinity,
    only_test_ids: nil,
    repeat_until_failure: 0,
    slowest: 0,
    slowest_modules: 0,
    trace: false
  ]

  @doc """
  Runs the given test modules and asserts that they have tests and that all of them pass.
  """
  @spec assert_pass(list(module)) :: true
  def assert_pass(modules) do
    result = run_tests(modules)

    assert match?(%{failures: 0, excluded: 0, skipped: 0}, result), result.output
    assert result.total > 0
  end

  @doc """
  Runs the given test modules in a run of their own, whatever the outer run was told to select, and
  returns its result with the output.
  """
  @spec run_tests(list(module)) :: map
  def run_tests(modules) do
    outer_config = ExUnit.configuration()
    restored_config = for {key, _value} <- @config, do: {key, outer_config[key]}

    ExUnit.configure(@config)

    try do
      {result, output} = with_io(fn -> ExUnit.run(modules) end)

      Map.put(result, :output, output)
    after
      ExUnit.configure(restored_config)
    end
  end

  @doc """
  Starts the process that leases databases and sandboxes to the tests of nested runs, until the calling
  process's test or module ends. The databases it makes are dropped then.

  For a setup_all block, since the first lease builds the schema.
  """
  @spec start_databases!() :: :ok
  def start_databases! do
    run_id =
      4
      |> :crypto.strong_rand_bytes()
      |> Base.encode16(case: :lower)

    run = %{DatabaseBootstrap.run() | run_id: run_id}
    on_exit(fn -> DatabaseBootstrap.drop_copies!(run) end)

    supervisor =
      start_supervised!(%{
        id: :supervisor,
        start: {Supervisor, :start_link, [[], [strategy: :one_for_one]]},
        type: :supervisor
      })

    # Enough for the modules that run at once, however many cases the outer run has.
    Databases.start_under!(supervisor, max_cases: @config[:max_cases], run: run)
  end
end
