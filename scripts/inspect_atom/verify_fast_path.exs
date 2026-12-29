# Script to verify the fast path the client's atom inspection takes against the BEAM.
#
# The client renders an atom without asking Elixir when its name is a plain ASCII identifier -
# a lowercase letter or underscore, then letters, digits and underscores, optionally closed by
# "?" or "!". Everything else it hands to its port of Macro.inspect_atom/3, which the differential
# test of Macro compares with the server. The script proves this fast path agrees with it, over:
#
#   * every such name of 1 and 2 characters, plain and with each closing punctuation
#   * every such name of 3 characters
#   * the words Elixir gives meaning to (operators, keywords), which the pattern also matches
#   * the names real code uses: every atom in the modules of the Elixir and OTP applications
#     listed below, which covers their module and function names
#
# nil, true and false are left out of the literal format on purpose: they render as themselves,
# with no leading colon, and the client answers them before the fast path is reached.

first_chars = [?_ | Enum.to_list(?a..?z)]
rest_chars = first_chars ++ Enum.to_list(?A..?Z) ++ Enum.to_list(?0..?9)
closings = [~c"", ~c"?", ~c"!"]

singles =
  for char <- first_chars, closing <- closings, do: [char] ++ closing

doubles =
  for first <- first_chars, second <- rest_chars, closing <- closings do
    [first, second] ++ closing
  end

triples =
  for first <- first_chars, second <- rest_chars, third <- rest_chars do
    [first, second, third]
  end

# Words Elixir treats as operators or keywords, which the pattern matches like any other name.
special_words =
  ~w(after and catch do else end fn in not or rescue when unless if case cond try receive raise
     use import require alias defmodule def defp defmacro __MODULE__ __ENV__)

apps = [:elixir, :ex_unit, :kernel, :mix, :stdlib]

# An application that isn't loaded has no module list.
Enum.each(apps, &Application.load/1)

app_names =
  for app <- apps,
      module <- Application.spec(app, :modules),
      beam_path = :code.which(module),
      {:ok, {_module, [atoms: atoms]}} = :beam_lib.chunks(beam_path, [:atoms]),
      {_index, atom} <- atoms,
      uniq: true do
    Atom.to_string(atom)
  end

names =
  (Enum.map(singles ++ doubles ++ triples, &List.to_string/1) ++ special_words ++ app_names)
  |> Enum.uniq()
  |> Enum.filter(&Regex.match?(~r/^[a-z_][a-zA-Z0-9_]*[?!]?$/, &1))

IO.puts("Checking #{length(names)} names against the three source formats...")

mismatches =
  Enum.flat_map(names, fn name ->
    atom = String.to_atom(name)

    expected = [
      {:literal, ":" <> name},
      {:key, name <> ":"},
      {:remote_call, name}
    ]

    Enum.flat_map(expected, fn {format, expected_output} ->
      # nil, true and false never reach the fast path in literal format.
      if format == :literal and name in ~w(nil true false) do
        []
      else
        actual_output = Macro.inspect_atom(format, atom)

        if actual_output == expected_output do
          []
        else
          [{name, format, expected_output, actual_output}]
        end
      end
    end)
  end)

Enum.each(Enum.take(mismatches, 20), fn {name, format, expected, actual} ->
  IO.puts("MISMATCH #{inspect(name)} as #{format}: expected #{expected}, got #{actual}")
end)

# The client renders an alias without asking Elixir either, dropping the "Elixir." prefix unless
# what follows is Elixir itself. The names checked here cover the segments that make a name an
# alias at all.
alias_names =
  [
    "Elixir",
    "Elixir.Elixir",
    "Elixir.Elixir.Foo",
    "Elixir.ElixirFoo",
    "Elixir.Foo",
    "Elixir.Foo.Bar",
    "Elixir.Foo.Bar.Baz",
    "Elixir.F",
    "Elixir.Foo1",
    "Elixir.Foo_Bar"
  ] ++ Enum.map(["String", "Kernel", "Hologram.Component"], &("Elixir." <> &1))

# Names that only look like an alias, so the client leaves the prefix where it is. The rendering
# is written out rather than derived, since deriving it would compare Macro with itself and pass
# whatever the client did - what these pin is that the prefix survives.
non_alias_names = [
  {"Elixir.foo", ~s(:"Elixir.foo")},
  {"Elixir.", ~s(:"Elixir.")},
  {"Elixir.Foo?", ~s(:"Elixir.Foo?")},
  {"Elixir.Foo.", ~s(:"Elixir.Foo.")},
  {"Elixir.Foo.bar", ~s(:"Elixir.Foo.bar")},
  {"ElixirFoo", ":ElixirFoo"},
  {"Elixir Foo", ~s(:"Elixir Foo")}
]

expected_alias_names =
  Enum.map(Enum.uniq(alias_names), fn name ->
    is_elixir_itself =
      name in ["Elixir", "Elixir.Elixir"] or String.starts_with?(name, "Elixir.Elixir.")

    expected_output =
      if is_elixir_itself, do: name, else: String.replace_prefix(name, "Elixir.", "")

    {name, expected_output}
  end)

alias_mismatches =
  Enum.flat_map(expected_alias_names ++ non_alias_names, fn {name, expected_output} ->
    actual_output = Macro.inspect_atom(:literal, String.to_atom(name))

    if actual_output == expected_output do
      []
    else
      [{name, :literal, expected_output, actual_output}]
    end
  end)

Enum.each(alias_mismatches, fn {name, format, expected, actual} ->
  IO.puts("MISMATCH #{inspect(name)} as #{format}: expected #{expected}, got #{actual}")
end)

IO.puts(
  "Checked #{length(expected_alias_names)} aliases and #{length(non_alias_names)} names that only look like one."
)

if mismatches == [] and alias_mismatches == [] do
  IO.puts("OK: the fast paths match the server on every name")
else
  IO.puts("FAIL: #{length(mismatches) + length(alias_mismatches)} mismatches")
  System.halt(1)
end
