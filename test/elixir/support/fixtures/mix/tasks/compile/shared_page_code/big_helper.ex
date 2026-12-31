# credo:disable-for-this-file Credo.Check.Readability.Specs
# Its function is big enough to go into a file of its own when two pages call it.
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.SharedPageCode.BigHelper do
  for index <- 1..300 do
    line = "big helper text number #{index}, long enough to make the function big"

    def text(unquote(index)), do: unquote(line)
  end

  def text(_index), do: "no text"
end
