# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module48 do
  @exported_regex ~r/abc/E

  def capture_compile, do: &:re.compile/2

  def compile_dynamic(source), do: Regex.compile!(source)

  def exported_regex_from_attribute, do: @exported_regex

  def exported_regex_inline, do: ~r/abc/E

  def interpolated_regex(source), do: ~r/a#{source}/

  def plain_regex, do: ~r/abc/

  def replace_3(string), do: :re.replace(string, "abc", "xyz")

  def replace_4(string), do: :re.replace(string, "abc", "xyz", [:global])

  def run_2(string), do: :re.run(string, "abc")

  def run_3(string), do: :re.run(string, "abc", [:global])

  def run_in_lambda(strings), do: Enum.map(strings, fn string -> :re.run(string, "abc") end)

  def run_regex(regex, string), do: Regex.match?(regex, string)

  def split_2(string), do: :re.split(string, "abc")

  def split_3(string), do: :re.split(string, "abc", [:trim])
end
