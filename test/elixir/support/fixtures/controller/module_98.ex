# credo:disable-for-this-file Credo.Check.Consistency.ExceptionNames
# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module98 do
  defexception message: "expected throwing status error"

  defimpl Plug.Exception do
    # Fixture intentionally throws; Dialyzer flags this as no_return otherwise.
    @dialyzer {:no_return, status: 1}

    def actions(_exception), do: []

    def status(_exception), do: throw(:expected_status_throw)
  end
end
