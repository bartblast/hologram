# A helper module that only a page's middleware calls.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module19 do
  alias Hologram.Test.Fixtures.Entity.Module2

  @spec entity :: struct
  def entity, do: %Module2{}
end
