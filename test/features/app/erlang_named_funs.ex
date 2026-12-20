# Modules named without the Elixir prefix, which the compiler builds from their BEAM files, not from
# their Elixir source, so the funs they make carry the BEAM's identity.
defmodule :hologram_feature_tests_funs do
  def adder(number), do: fn other -> number + other end
end

# No client code calls this module, so the page's bundle doesn't have its code.
defmodule :hologram_feature_tests_unbundled_funs do
  def multiplier(number), do: fn other -> number * other end
end
