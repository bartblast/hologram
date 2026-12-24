# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module60 do
  @compile {:inline, my_fun_4: 1}

  # erlc passes on the list the param already holds, so the compiled code doesn't show its length.
  def my_fun_1([a, b]), do: spawn(__MODULE__, :target_1, [a, b])

  def my_fun_2([a, b]), do: Process.hibernate(__MODULE__, :target_2, [a, b])

  def my_fun_3(args), do: my_fun_4(args)

  def target_1(a, b), do: {a, b}

  def target_2(a, b), do: {a, b}

  def target_3(a, b), do: {a, b}

  defp my_fun_4([a, b]), do: spawn(__MODULE__, :target_3, [a, b])
end
