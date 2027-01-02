defmodule Hologram.Compiler.Bytecode.Differential.MacroTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.Differential

  @moduletag :tmp_dir

  # What the random names are made of: characters that identifiers can have in each place, quotes and
  # other punctuation, whitespace, characters that are invisible, combining or change under NFKC, and
  # parts of an alias.
  @name_parts String.graphemes("aBz_09?!@. \"'\\\#{}%&éΩß漢ñ𝔸℘·ﬁ²ªⅧ😀\n\t\e\0\d") ++
                [
                  "\u0085",
                  "\u00A0",
                  "\u0301",
                  "\u0345",
                  "\u0600",
                  "\u200D",
                  "\u202E",
                  "\u2028",
                  "\uE000",
                  "\uFEFF",
                  "\u{E0001}",
                  "\u{10FFFF}",
                  "a\u030A",
                  "\#{",
                  "Elixir",
                  "Elixir."
                ]

  @random_names_count 1_500

  @source_formats [:literal, :key, :remote_call]

  @special_names ~w(
    & ... ! ^ not + - ~~~ @ <- \\\\ when :: | = || ||| or && &&& and == != =~ === !== < <= >= > |> <<<
    >>> <~ ~> <<~ ~>> <~> <|> in ^^^ ++ -- .. <> +++ --- * / ** . ..// -> => % %{} {} <<>> [] \(\) , ;
    do end fn after else rescue catch nil true false __MODULE__ __aliases__ __block__ Elixir
    Elixir.Elixir Elixir.Elixir.Foo Elixir.Foo Elixir.foo
  )

  defp calls(names, extra_args) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    for name <- names, format <- @source_formats, do: [format, String.to_atom(name) | extra_args]
  end

  defp random_names do
    :rand.seed(:exsss, {1, 2, 3})

    for _index <- 1..@random_names_count do
      Enum.map_join(1..:rand.uniform(5), fn _index -> Enum.random(@name_parts) end)
    end
  end

  test "Macro.inspect_atom/2,3", %{tmp_dir: tmp_dir} do
    one_character_names = for code_point <- 0..0x7FF, do: <<code_point::utf8>>
    names = Enum.uniq(["" | @special_names] ++ one_character_names ++ random_names())

    run =
      assert_module_runs_like_beam(Macro, tmp_dir,
        only: [inspect_atom: 2, inspect_atom: 3],
        args: %{
          {:inspect_atom, 2} => calls(@special_names, []),
          {:inspect_atom, 3} => calls(names, [[]])
        },
        on_beam_limit: :flunk,
        ported: [{Macro, :inspect_atom, 3}, {String.Tokenizer, :tokenize, 1}]
      )

    # A call that reached a function the client lacks wasn't compared.
    assert run.skipped_calls == %{}
  end
end
