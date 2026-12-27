defmodule Hologram.Test.Fixtures.Stdlib.Helper do
  @spec value() :: :fixture
  def value, do: :fixture
end

ExUnit.start(exclude: [:left_out], include: [:brought_back])
