# credo:disable-for-this-file Credo.Check.Readability.Specs
# Names functions of Module75 in data that looks like a start tuple, and one in a child spec.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module74 do
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module75

  def helper(module, function, args), do: {module, function, args}

  def my_fun(arg) do
    {
      {Module75, :in_tuple, [arg]},
      helper(Module75, :in_call, [arg]),
      %{id: :my_child, start: {Module75, :in_child_spec, [arg]}}
    }
  end
end
