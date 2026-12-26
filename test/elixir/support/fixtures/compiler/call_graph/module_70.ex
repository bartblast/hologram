# credo:disable-for-this-file Credo.Check.Readability.Specs
# Functions that raise with :erlang.error/3, with an error_info in each form.
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module70 do
  def default_formatter(arg), do: :erlang.error(:badarg, [arg], error_info: %{})

  def named_function(arg) do
    :erlang.error(:badarg, [arg], error_info: %{module: :my_formatter, function: :my_format})
  end

  def named_module(arg), do: :erlang.error(:badarg, [arg], error_info: %{module: :my_formatter})

  def no_error_info(arg), do: :erlang.error(:badarg, [arg], [])

  def unknown_module(arg, module) do
    :erlang.error(:badarg, [arg], error_info: %{module: module})
  end

  def unknown_options(arg, options), do: :erlang.error(:badarg, [arg], options)
end
