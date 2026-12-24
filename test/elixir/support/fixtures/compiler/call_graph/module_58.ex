# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module58 do
  def heavy_apply(arg), do: apply(:io_lib, :format, ["~p", [arg]])

  def heavy_capture, do: &:io_lib.format/2

  def heavy_chars_limit(arg), do: :io_lib.format("~s", [arg], [{:chars_limit, 10}])

  def heavy_format(arg), do: :io_lib.format("~p", [arg])

  def heavy_format_by_name(module, arg), do: module.format("~p", [arg])

  def heavy_format_by_variable(format, arg), do: :io_lib.format(format, [arg])

  # :beam_lib.format_error/1 calls :io_lib.format/2 with a format that has ~p.
  def heavy_library_function(reason), do: :beam_lib.format_error(reason)

  def light_apply(arg), do: apply(:io_lib, :format, ["~s", [arg]])

  def light_format(arg), do: :io_lib.format("~s, ~w~n", [arg, arg])
end
