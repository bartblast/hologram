# No client code names this module: the protocol reflection page puts a struct of it into the state
# in init/3. Its message function calls __schema__/1 on a module it reads from the struct, and is the
# only code the page can run that calls that function.
defmodule HologramFeatureTests.ExceptionReflectionFixture do
  defexception [:schema_module]

  @impl Exception
  def message(exception) do
    fields = exception.schema_module.__schema__(:fields)

    "fields(#{Enum.join(fields, ", ")})"
  end
end
