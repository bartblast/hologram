# credo:disable-for-this-file Credo.Check.Readability.Specs
# A supervisor with a child in each form: a module, a {module, arg} tuple and a child spec map.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module51 do
  use Supervisor

  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module50
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module52
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module53
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module55

  @impl Supervisor
  def init(arg) do
    children = [
      Module50,
      Module55,
      {Module52, arg},
      %{id: :my_child, start: {Module53, :start, [arg, 1]}}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
