# The message has the PID of the process it's worked out in.
defmodule HologramFeatureTests.SelfExceptionFixture do
  defexception []

  @impl Exception
  def message(_exception) do
    "raised in #{inspect(self())}"
  end
end
