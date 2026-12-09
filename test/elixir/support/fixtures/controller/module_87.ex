# credo:disable-for-this-file Credo.Check.Consistency.ExceptionNames
# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module87 do
  defexception message: "expected named status error"

  defimpl Plug.Exception do
    def actions(_exception), do: []

    def status(_exception), do: :internal_server_error
  end
end
