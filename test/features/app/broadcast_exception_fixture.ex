# Only SchemaBroadcaster names this module. Its message function calls __schema__/2 on a module it
# reads from the struct. Naming the module in any other app code would silently stop testing that the
# call works for an exception only broadcasting code names.
defmodule HologramFeatureTests.BroadcastExceptionFixture do
  defexception [:schema_module]

  @impl Exception
  def message(exception) do
    "type(#{exception.schema_module.__schema__(:type, :title)})"
  end
end
