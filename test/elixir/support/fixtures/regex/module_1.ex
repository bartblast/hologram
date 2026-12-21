# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Regex.Module1 do
  # These functions pass :re an exported pattern it doesn't take, so they always raise.
  @dialyzer {:nowarn_function,
             compile_exported: 0,
             inspect_exported: 0,
             replace_exported: 1,
             run_bare: 1,
             split_exported: 1}

  @exported_regex ~r/(a)b/iE

  def exported_from_attribute, do: @exported_regex.re_pattern

  def exported_inline, do: ~r/(a)b/iE.re_pattern

  def exported_non_ascii, do: ~r/(é)$/uE.re_pattern

  def exported_utf_verb, do: ~r/(*UTF)^.$/E.re_pattern

  def exported_equal?, do: @exported_regex == ~r/(a)b/iE

  def exported_equal_to_compiled?(source) do
    {:ok, exported} = :re.compile(source, [:export, :caseless])

    exported == exported_inline()
  end

  def run_exported(string), do: :re.run(string, :re.import(exported_inline()))

  def run_exported_non_ascii(string), do: :re.run(string, :re.import(exported_non_ascii()))

  def run_exported_utf_verb(string), do: :re.run(string, :re.import(exported_utf_verb()))

  def run_plain(string), do: :re.run(string, ~r/(a)b/i.re_pattern)

  def run_plain_non_ascii(string), do: :re.run(string, ~r/(é)$/u.re_pattern)

  def compile_exported, do: :re.compile(exported_inline())

  def inspect_exported, do: :re.inspect(exported_inline(), :namelist)

  def replace_exported(string), do: :re.replace(string, exported_inline(), "x")

  def run_bare(string), do: :re.run(string, exported_inline())

  def split_exported(string), do: :re.split(string, exported_inline())
end
