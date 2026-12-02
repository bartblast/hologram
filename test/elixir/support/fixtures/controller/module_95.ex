# credo:disable-for-this-file Credo.Check.Consistency.ExceptionNames
# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Controller.Module95 do
  defexception plug_status: 404

  # Fixture intentionally throws; Dialyzer flags this as no_return otherwise.
  @dialyzer {:no_return, message: 1}

  @impl Exception
  def message(_exception) do
    throw(:expected_message_throw)
  end
end
