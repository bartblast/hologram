defmodule HologramFeatureTests.ErrorCodeFixture do
  defexception [:code]

  @impl Exception
  def message(exception) do
    "own message with code #{exception.code}"
  end
end
