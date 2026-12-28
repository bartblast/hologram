# No client code names this module: the server exception callbacks page puts the module itself into
# the state in init/3, so its exception function reaches the browser only in a chunk of its own.
# Naming the module in client code would silently stop testing that.
defmodule HologramFeatureTests.ExceptionCallbackFixture do
  defexception [:code]

  @impl Exception
  def exception(code) do
    %__MODULE__{code: code * 2}
  end

  @impl Exception
  def message(exception) do
    "exception callback(#{exception.code})"
  end
end
