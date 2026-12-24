# credo:disable-for-this-file Credo.Check.Readability.Specs
# A supervisor with a child in each form: a module, a {module, arg} tuple and a child spec map.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module62 do
  use Supervisor

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module61
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module63
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module64
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module66

  @impl Supervisor
  def init(arg) do
    children = [
      Module61,
      Module66,
      {Module63, arg},
      %{id: :my_child, start: {Module64, :start, [arg, 1]}}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
