# No client code names this module: the server exceptions page puts a struct of it into the state
# in init/3, so its blame function reaches the browser only in the type's chunk. Naming the module
# in client code would silently stop testing that.
defmodule HologramFeatureTests.ExceptionBlameFixture do
  defexception blamed?: false

  @impl Exception
  def blame(exception, stacktrace) do
    {%{exception | blamed?: true}, stacktrace}
  end

  @impl Exception
  def message(exception) do
    if exception.blamed? do
      "exception blame(blamed)"
    else
      "exception blame(not blamed)"
    end
  end
end
