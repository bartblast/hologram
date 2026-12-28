# Modules the module info page asks about. Each one is asked in a single way, since any call that
# ships a module's info serves the others.

defmodule HologramFeatureTests.ModuleInfoFixture do
  Module.register_attribute(__MODULE__, :label, persist: true)

  @external_resource __ENV__.file
  @label "first"

  def value, do: private_value()

  defp private_value, do: 1
end

defmodule HologramFeatureTests.InfoFunctionFixture do
  def value, do: 2
end

# Client code calls value/0, so the browser has the module, but no code may name its module_info/0,1
# or __info__/1, otherwise its info ships.
defmodule HologramFeatureTests.UnnamedModuleInfoFixture do
  def value, do: 3
end
