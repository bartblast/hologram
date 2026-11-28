# No client code names this module: the server exceptions page puts the module itself into the
# state in init/3 and an action raises it, so its exception function reaches the browser only in
# the type's chunk. Naming the module in client code would silently stop testing that.
defmodule HologramFeatureTests.ExceptionModuleFixture do
  defexception [:code]

  @impl Exception
  def exception(code) do
    %__MODULE__{code: code}
  end

  @impl Exception
  def message(exception) do
    "exception module(#{exception.code})"
  end
end
