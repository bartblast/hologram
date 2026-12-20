defmodule HologramFeatureTests.CustomExceptionFixture do
  defexception [:message]

  @impl Exception
  def exception(opts) do
    %__MODULE__{message: "custom exception: #{Keyword.get(opts, :detail, "no detail")}"}
  end
end
