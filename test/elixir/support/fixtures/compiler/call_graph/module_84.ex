# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module84 do
  def heavy_by_name(module, text, replacement), do: module.replace(text, "a", replacement)

  def heavy_capture, do: &String.replace/3

  def heavy_empty_pattern(text), do: String.replace(text, "", "b")

  def heavy_fun(text, fun), do: String.replace(text, "a", fun)

  def heavy_list(text), do: String.replace(text, ["a", "b"], "c")

  def heavy_pattern(text, pattern), do: String.replace(text, pattern, "b")

  def light_apply(text), do: apply(String, :replace, [text, "a", "b"])

  def light_literals(text) do
    text
    |> String.replace("a", "b")
    |> String.replace("c", "")
  end
end
