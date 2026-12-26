# No app code names this module: the test passes a struct of it to a helper that broadcasts what it is
# given. Its message function calls __schema__/2 on a module it reads from the struct. Naming the
# module in app code would silently stop testing that the call works for an exception no app code
# names. So would calling __schema__/2 on a module the calling code doesn't name anywhere else in the
# app, since every schema's chunk would then hold the function because of that call.
defmodule HologramFeatureTests.BroadcastExceptionFixture do
  defexception [:schema_module]

  @impl Exception
  def message(exception) do
    "type(#{exception.schema_module.__schema__(:type, :title)})"
  end
end
