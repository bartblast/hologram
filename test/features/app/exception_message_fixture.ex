# No client code names this module: the server exceptions page puts a struct of it into the state
# in init/3, so its message function, and the helper function that one calls, reach the browser
# only in the type's chunk. Naming the module in client code would silently stop testing that.
defmodule HologramFeatureTests.ExceptionMessageFixture do
  alias HologramFeatureTests.ExceptionMessageHelper

  defexception [:code]

  @impl Exception
  def message(exception) do
    ExceptionMessageHelper.describe(exception.code)
  end
end
