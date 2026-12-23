# credo:disable-for-this-file Credo.Check.Readability.Specs
# A supervisor with a child in each form: a module, a {module, arg} tuple and a child spec map.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module59 do
  use Supervisor

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module58
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module60
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module61
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module63

  @impl Supervisor
  def init(arg) do
    children = [
      Module58,
      Module63,
      {Module60, arg},
      %{id: :my_child, start: {Module61, :start, [arg, 1]}}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
