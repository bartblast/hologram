# credo:disable-for-this-file Credo.Check.Readability.Specs
# A supervisor that gets its children by a variable, a branch and a function, and a start function by a
# variable. The DynamicSupervisor it starts adds an arg to the ones in the child spec.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module68 do
  use Supervisor

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module63
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module64
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module66
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module69
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module70

  @impl Supervisor
  def init(arg) do
    variable_child = Module63
    branch_child = if arg, do: Module66
    start = {Module64, :start, [arg, 1]}

    children = [
      variable_child,
      branch_child,
      function_child(),
      %{id: :my_child, start: start},
      {DynamicSupervisor, name: :my_supervisor, extra_arguments: [arg]}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  def start_dynamic_child(arg) do
    child_spec = %{id: :my_dynamic_child, start: {Module70, :start_link, [arg]}}
    DynamicSupervisor.start_child(:my_supervisor, child_spec)
  end

  defp function_child, do: Module69
end
