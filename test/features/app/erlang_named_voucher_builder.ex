# A module named without the Elixir prefix, which the compiler builds from its BEAM file, not from
# its Elixir source.
defmodule :hologram_feature_tests_voucher_builder do
  alias HologramFeatureTests.Entities.Voucher

  # The default of code is server-only, so the server takes the first clause of each case and the
  # browser the second one: brancher(x, y).(3) gives {x, y, 3} on the server and {y, 2, 3} in the
  # browser.
  def brancher(x, y) do
    voucher = %Voucher{}

    first =
      case voucher do
        %{code: "default-value-kept-on-server"} -> x
        _voucher -> y
      end

    second =
      case voucher do
        %{code: "default-value-kept-on-server"} -> y
        _voucher -> 2
      end

    fn third -> {first, second, third} end
  end

  def build(name), do: %Voucher{name: name}

  def builder, do: fn name -> %Voucher{name: name} end
end
