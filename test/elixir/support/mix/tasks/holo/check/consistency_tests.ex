defmodule Mix.Tasks.Holo.Check.ConsistencyTests do
  @moduledoc """
  Checks that each Elixir consistency test has a JavaScript twin with the same name and the other way
  round, or a mark with the reason why it has none.
  If there are any problems, the task exits with code 1.

  The marks are a `// Client-only: <reason>` comment directly above a JavaScript statement, and a
  `server_only: "<reason>"` tag in Elixir.

  ## Examples

      $ mix holo.check.consistency_tests

      $ mix holo.check.consistency_tests erlang/zlib interpreter/inspect
  """

  use Mix.Task

  alias Hologram.Test.ConsistencyTests

  @requirements ["app.config"]

  @doc false
  @impl Mix.Task
  def run(args) do
    # The test modules the check compiles use it.
    Mix.ensure_application!(:ex_unit)

    run(args, File.cwd!())
  end

  @doc false
  @spec run([ConsistencyTests.pair()], Path.t()) :: :ok
  def run(pairs, root_dir) do
    case ConsistencyTests.check(pairs, root_dir) do
      {:ok, problems} -> print_result_and_exit(problems)
      {:error, message} -> Mix.raise(message)
    end
  end

  defp format_problem(%{name: nil} = problem) do
    "  * #{problem.file}:#{problem.line}: #{problem.message}"
  end

  defp format_problem(problem) do
    ~s(  * #{problem.file}:#{problem.line}: "#{problem.name}": #{problem.message})
  end

  defp green(text) do
    IO.ANSI.green() <> text <> IO.ANSI.reset()
  end

  defp print_result_and_exit([]) do
    "All consistency tests have a twin or a mark."
    |> green()
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    |> IO.puts()

    :ok
  end

  defp print_result_and_exit(problems) do
    "Found problems in consistency tests (#{length(problems)}):"
    |> red()
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    |> IO.puts()

    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    Enum.each(problems, &IO.puts(red(format_problem(&1))))

    exit({:shutdown, 1})
  end

  defp red(text) do
    IO.ANSI.red() <> text <> IO.ANSI.reset()
  end
end
