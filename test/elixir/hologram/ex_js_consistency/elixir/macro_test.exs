defmodule Hologram.ExJsConsistency.Elixir.MacroTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/macro_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  defp assert_formats(atom, literal, key, remote_call) do
    results =
      for format <- [:literal, :key, :remote_call], do: Macro.inspect_atom(format, atom, [])

    assert results == [literal, key, remote_call]
  end

  defp assert_function_clause_error(args) do
    # The server's message goes on with the function's clauses
    expected_msg =
      "Macro.inspect_atom/3"
      |> build_function_clause_error_msg(args)
      |> Regex.escape()
      |> then(&Regex.compile!("^" <> &1))

    assert_error FunctionClauseError, expected_msg, {Macro, :inspect_atom, args}
  end

  describe "inspect_atom/3" do
    test "an identifier" do
      assert_formats(:foo?, ":foo?", "foo?:", "foo?")
    end

    test "an operator" do
      assert_formats(:<>, ":<>", "<>:", "<>")
    end

    test "an operator that is a word" do
      assert_formats(:and, ":and", "and:", "and")
    end

    test "an operator quoted outside a call" do
      assert_formats(:"::", ~S':"::"', ~S'"::":', "::")
    end

    test "a special form" do
      assert_formats(:%{}, ":%{}", "%{}:", ~S'"%{}"')
    end

    test "an operator that can't be called" do
      assert_formats(:..//, ":..//", "..//:", ~S'"..//"')
    end

    test "an alias" do
      assert_formats(:"Elixir.Foo.Bar", "Foo.Bar", ~S'"Elixir.Foo.Bar":', ~S'"Elixir.Foo.Bar"')
    end

    test "Elixir" do
      assert_formats(:"Elixir", "Elixir", ~S'"Elixir":', ~S'"Elixir"')
    end

    test "Elixir.Elixir" do
      assert_formats(:"Elixir.Elixir", "Elixir.Elixir", ~S'"Elixir.Elixir":', ~S'"Elixir.Elixir"')
    end

    test "an alias nested in Elixir.Elixir" do
      assert_formats(
        :"Elixir.Elixir.Foo",
        "Elixir.Elixir.Foo",
        ~S'"Elixir.Elixir.Foo":',
        ~S'"Elixir.Elixir.Foo"'
      )
    end

    test "a lowercase name after Elixir" do
      assert_formats(:"Elixir.foo", ~S':"Elixir.foo"', ~S'"Elixir.foo":', ~S'"Elixir.foo"')
    end

    test "a capitalized name" do
      assert_formats(:Foo, ":Foo", "Foo:", ~S'"Foo"')
    end

    test "an identifier with @" do
      assert_formats(:foo@, ":foo@", "foo@:", ~S'"foo@"')
    end

    test "a name with a space" do
      assert_formats(:"a b", ~S':"a b"', ~S'"a b":', ~S'"a b"')
    end

    test "a name with characters to escape" do
      assert_formats(:"a\"\#{\n", ~S':"a\"\#{\n"', ~S'"a\"\#{\n":', ~S'"a\"\#{\n"')
    end

    test "an empty name" do
      assert_formats(:"", ~S':""', ~S'"":', ~S'""')
    end

    test "a non-ASCII identifier" do
      assert_formats(:é, ":é", "é:", "é")
    end

    test "a name that changes under NFKC" do
      assert_formats(:"µ", ~S':"µ"', ~S'"µ":', ~S'"µ"')
    end

    test "nil" do
      assert_formats(nil, "nil", "nil:", "nil")
    end

    test "true" do
      assert_formats(true, "true", "true:", "true")
    end

    test "false" do
      assert_formats(false, "false", "false:", "false")
    end

    test "escapes with the function given in the escape option" do
      opts = [escape: fn text, char -> ["<", text, char, ">"] end]

      results = [
        Macro.inspect_atom(:literal, :"a b", opts),
        Macro.inspect_atom(:key, :"a b", opts),
        Macro.inspect_atom(:remote_call, :"a b", opts),
        # Not called for a name with nothing to escape
        Macro.inspect_atom(:key, Foo, opts)
      ]

      assert results == [~S':"<a b">"', ~S'"<a b">":', ~S'"<a b">"', ~S'"Elixir.Foo":']
    end

    test "escapes as by default when the escape option is nil" do
      assert Macro.inspect_atom(:key, :"a\nb", escape: nil) == ~S'"a\nb":'
    end

    test "raises FunctionClauseError if the format isn't one of the three" do
      assert_function_clause_error([:abc, :a, []])
    end

    test "raises FunctionClauseError if the format isn't an atom" do
      assert_function_clause_error(["key", :a, []])
    end

    test "raises FunctionClauseError if the second argument isn't an atom" do
      assert_function_clause_error([:literal, "a", []])
    end
  end
end
