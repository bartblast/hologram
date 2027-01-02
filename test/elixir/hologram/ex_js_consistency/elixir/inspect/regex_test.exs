defmodule Hologram.ExJsConsistency.Elixir.Inspect.RegexTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/regex_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @colored_opts %Inspect.Opts{syntax_colors: [regex: :red, string: :blue]}

  defp inspect_text(term, opts \\ %Inspect.Opts{}) do
    case Inspect.Regex.inspect(term, opts) do
      {doc, _opts} -> format_doc(doc)
      doc -> format_doc(doc)
    end
  end

  defp regex_fixture(source, opts \\ []) do
    struct!(Regex, opts: opts, source: source)
  end

  describe "inspect/2" do
    for {letter, opts} <- [
          {"E", [:export]},
          {"U", [:ungreedy]},
          {"f", [:firstline]},
          {"i", [:caseless]},
          {"m", [:multiline]},
          {"s", [:dotall, {:newline, :anycrlf}]},
          {"u", [:unicode, :ucp]},
          {"x", [:extended]}
        ] do
      test "modifier #{letter}" do
        regex = regex_fixture("a", unquote(opts))

        assert inspect_text(regex) == "~r/a/" <> unquote(letter)
      end
    end

    test "several modifiers, in the reverse order of the options" do
      regex = regex_fixture("a", [:caseless, :dotall, {:newline, :anycrlf}, :multiline])

      assert inspect_text(regex) == "~r/a/msi"
    end

    test "options that no modifier stands for" do
      for {opts, expected} <- [
            {[:caseless, :anchored], ~S'Regex.compile!("a/\"", [:caseless, :anchored])'},
            {[:dotall], ~S'Regex.compile!("a/\"", [:dotall])'},
            {[:"unicode,ucp"], ~S'Regex.compile!("a/\"", [:"unicode,ucp"])'},
            {[:ucp, :unicode], ~S'Regex.compile!("a/\"", [:ucp, :unicode])'},
            {[:caseless | :multiline], ~S'Regex.compile!("a/\"", [:caseless | :multiline])'}
          ] do
        regex = regex_fixture(~s'a/"', opts)

        assert inspect_text(regex) == expected
      end
    end

    test "escapes in the source" do
      for {source, expected} <- [
            {"", "~r//"},
            {"a/b", ~S"~r/a\/b/"},
            {~S"a\/b", ~S"~r/a\/b/"},
            {~S"a\\/b", ~S"~r/a\\\/b/"},
            {~S"#{a}", ~S"~r/\#{a}/"},
            {~S"\#{a}", ~S"~r/\#{a}/"},
            {"#a", "~r/#a/"},
            {~S'"\d"', ~S'~r/"\d"/'},
            {"\0\a\b\e\d", ~S"~r/\0\a\x08\x1B\x7F/"},
            {"\f\n\r\t\v", ~S"~r/\f\n\r\t\v/"},
            {"é日😀", "~r/é日😀/"},
            {"\u200B\uFEFF", ~S"~r/\u200B\uFEFF/"},
            {<<97, 255, 47>>, ~S"~r/a\xFF\//"}
          ] do
        regex = regex_fixture(source)

        assert inspect_text(regex) == expected
      end
    end

    test "syntax_colors, colors a literal" do
      regex = regex_fixture("a", [:caseless])

      assert inspect_text(regex, @colored_opts) == "\e[31m~r/a/i\e[0m"
    end

    test "syntax_colors, colors only the parts of the Regex.compile! form" do
      regex = regex_fixture("a", [:anchored])

      assert inspect_text(regex, @colored_opts) ==
               ~s'Regex.compile!(\e[34m"a"\e[0m, [:anchored])'
    end

    test "raises FunctionClauseError for a source that isn't a binary" do
      assert_call_refused(
        {Inspect.Regex, :inspect, [regex_fixture(:a), %Inspect.Opts{}]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Regex.normalize/2", [:a, ""])}
      )
    end

    test "raises FunctionClauseError for options that aren't an %Inspect.Opts{}" do
      args = ["~r/a/", :regex, []]

      assert_call_refused(
        {Inspect.Regex, :inspect, [regex_fixture("a"), []]},
        {FunctionClauseError,
         build_function_clause_error_msg("Inspect.Algebra.color_doc/3", args)},
        [{Inspect.Algebra, :color_doc, args}, :caller]
      )
    end

    test "raises FunctionClauseError, with the regex engine" do
      for term <- [:a, %{}] do
        args = [term, %Inspect.Opts{}]

        assert_call_refused(
          {Inspect.Regex, :inspect, args},
          {FunctionClauseError, build_function_clause_error_msg("Inspect.Regex.inspect/2", args)}
        )
      end

      invalid_regex = regex_fixture("a", :a)

      # The message shows this regex as an Inspect.Error with the stacktrace of the process that prints it.
      error =
        assert_raise FunctionClauseError, fn ->
          Inspect.Regex.inspect(invalid_regex, %Inspect.Opts{})
        end

      assert {error.module, error.function, error.arity} == {Inspect.Regex, :inspect, 2}
    end
  end
end
