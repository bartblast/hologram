# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module15 do
  # A macro whose body the compiler has no IR for: it assigns to a variable named like the capture
  # operator, which only generated code can. The macro beside it is read.

  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module2

  defmacro readable do
    Module2
    |> take(1)
    |> Macro.escape()
  end

  defmacro unreadable do
    unquote(Macro.var(:&, nil)) = take(Module2, 2)
    Macro.escape(unquote(Macro.var(:&, nil)))
  end
end
