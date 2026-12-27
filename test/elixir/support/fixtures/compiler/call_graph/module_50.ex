# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module50 do
  @compile {:inline, my_fun_4: 1}

  def my_fun_1(value) when is_number(value) or is_binary(value), do: my_fun_2(value)

  def my_fun_3(value), do: {:ok, my_fun_4(value)}

  def my_fun_5(<<size, data::binary-size(size)>>), do: data

  def my_fun_6(<<codepoint::utf16, _rest::binary>>), do: codepoint

  def my_fun_7(<<size, data::binary-size(tuple_size({size}))>>), do: data

  def my_fun_8(<<size, data::binary-size(div(8, size))>>) when data > "b", do: data

  defp my_fun_2(<<first, _rest::binary>> = value) when first > 9, do: value

  defp my_fun_4(value) when is_pid(value), do: value
end
