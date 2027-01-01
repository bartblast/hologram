defmodule Hologram.ExJsConsistency.Elixir.Inspect.AlgebraTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/algebra_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  import Inspect.Algebra

  @moduletag :consistency

  defp assert_function_clause_error(function, args) do
    function_name = "Inspect.Algebra.#{function}/#{length(args)}"

    assert_call_refused(
      {Inspect.Algebra, function, args},
      {FunctionClauseError, build_function_clause_error_msg(function_name, args)}
    )
  end

  describe "color_doc/3" do
    test "returns the document as it is without colors" do
      doc = wrap_term("a")

      result = color_doc(doc, :atom, %Inspect.Opts{})

      assert :erts_debug.same(result, doc)
    end

    test "colors the document with the color of the key" do
      result =
        "a"
        |> color_doc(:atom, %Inspect.Opts{syntax_colors: [atom: :red]})
        |> format(80)
        |> IO.iodata_to_binary()

      assert result == "\e[31ma\e[0m"
    end

    test "raises FunctionClauseError for a term that isn't a document" do
      assert_function_clause_error(:color_doc, [1, :atom, %Inspect.Opts{}])
    end

    test "raises FunctionClauseError for options that aren't an %Inspect.Opts{}" do
      assert_function_clause_error(:color_doc, ["a", :atom, []])
    end

    test "raises FunctionClauseError for an %Inspect.Opts{} without syntax_colors" do
      assert_function_clause_error(:color_doc, ["a", :atom, %{__struct__: Inspect.Opts}])
    end
  end

  describe "format/2" do
    test "gives one binary without a collapse" do
      doc = group(glue("a", " ", "b"))

      assert format(doc, 80) == "a b"
      assert format(doc, 1) == "a\nb"
      assert format(doc, :infinity) == "a b"
    end

    test "gives a list with a collapse" do
      doc = concat(collapse_lines(1), concat(line(), concat(line(), "a")))

      assert format(doc, 80) == ["", "\n", "", "a"]
    end

    test "raises FunctionClauseError for a width that isn't one" do
      assert_function_clause_error(:format, ["a", -1])
    end
  end

  describe "to_doc/2" do
    test "gives the document of the term" do
      assert to_doc(255, %Inspect.Opts{base: :hex}) == "0xFF"
    end
  end

  describe "to_doc_with_opts/2" do
    test "gives the given options back when nothing counts against the limit" do
      opts = wrap_term(%Inspect.Opts{})

      assert {"1", result_opts} = to_doc_with_opts(1, opts)
      assert :erts_debug.same(result_opts, opts)
    end

    test "gives the options with what is left of the limit" do
      opts = %Inspect.Opts{limit: 10}

      assert {_doc, result_opts} = to_doc_with_opts([1, 2], opts)
      assert result_opts == %Inspect.Opts{limit: 8}

      # The options given stay as they were
      assert opts == %Inspect.Opts{limit: 10}
    end

    test "raises FunctionClauseError for options that aren't an %Inspect.Opts{}" do
      assert_function_clause_error(:to_doc_with_opts, [1, []])
    end
  end
end
