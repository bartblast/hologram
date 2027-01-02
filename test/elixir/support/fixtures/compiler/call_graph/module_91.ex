# credo:disable-for-this-file Credo.Check.Readability.Specs
# A translator added to Logger, or set in the config of its filter. Logger calls it by name.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module91 do
  def my_fun, do: Logger.add_translator({__MODULE__, :my_translate})

  def my_filters_fun(filters), do: :logger.set_primary_config(:filters, filters)

  def my_set_fun do
    config = %{otp: true, sasl: false, translators: [{__MODULE__, :my_translate}]}
    filters = [logger_translator: {&Logger.Utils.translator/2, config}]
    :logger.set_primary_config(:filters, filters)
  end

  def my_translate(_min_level, _level, _kind, _message), do: :none
end
