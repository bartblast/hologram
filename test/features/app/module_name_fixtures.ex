# Module names whose JS names used to collide or not be valid JS identifiers.

# credo:disable-for-next-line Credo.Check.Readability.ModuleNames
defmodule HologramFeatureTests.ModuleNames.Foo_Bar do
  def value, do: "Foo_Bar"
end

defmodule HologramFeatureTests.ModuleNames.Foo.Bar do
  def value, do: "Foo.Bar"
end

defmodule :"Elixir.HologramFeatureTests.ModuleNames.Dash-Mod" do
  def value, do: "Dash-Mod"
end
