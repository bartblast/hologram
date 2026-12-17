# A module named without the Elixir prefix, which the compiler builds from its BEAM file, not from
# its Elixir source.
defmodule :hologram_feature_tests_voucher_builder do
  alias HologramFeatureTests.Entities.Voucher

  def build(name), do: %Voucher{name: name}
end
