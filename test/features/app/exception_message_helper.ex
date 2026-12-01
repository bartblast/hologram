# Only the message function of the exception message fixture calls this module, so its function
# reaches the browser in that type's chunk alone.
defmodule HologramFeatureTests.ExceptionMessageHelper do
  def describe(code) do
    "exception message(#{code})"
  end
end
