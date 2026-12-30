# The structs the inspect page prints in the browser. No fields are in alphabetical order, so a text
# with them in the order of defstruct can't come from sorted keys.

defmodule HologramFeatureTests.InspectFixtures.DerivedStruct do
  @derive {Inspect, except: [:secret]}
  defstruct [:secret, :name]
end

defmodule HologramFeatureTests.InspectFixtures.ImplementedStruct do
  defstruct [:currency, :amount]
end

defmodule HologramFeatureTests.InspectFixtures.PlainStruct do
  defstruct [:size, :label, :held_on]
end

defmodule HologramFeatureTests.InspectFixtures.RaisingStruct do
  defstruct [:value]
end

defimpl Inspect, for: HologramFeatureTests.InspectFixtures.ImplementedStruct do
  import Inspect.Algebra

  def inspect(struct, opts) do
    concat(["#Price<", to_doc(struct.amount, opts), " ", struct.currency, ">"])
  end
end

defimpl Inspect, for: HologramFeatureTests.InspectFixtures.RaisingStruct do
  def inspect(_struct, _opts) do
    raise ArgumentError, "my message"
  end
end
