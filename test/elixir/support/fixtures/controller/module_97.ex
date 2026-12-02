# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module97 do
  defstruct []

  defimpl Inspect do
    # Fixture intentionally throws; Dialyzer flags this as no_return otherwise.
    @dialyzer {:no_return, inspect: 2}

    def inspect(_struct, _opts) do
      throw(:expected_inspect_throw)
    end
  end
end
