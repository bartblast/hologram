defmodule Hologram.ExJsConsistency.Elixir.Inspect.AnyTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/any_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  alias Hologram.Test.Fixtures.ExJsConsistency.Elixir.Inspect.Any.Module1

  @moduletag :consistency

  # Elixir 1.19 refuses these terms, and the client prints them on each version.
  @skip_without_erlang_syntax Version.match?(System.version(), "< 1.20.0")

  describe "inspect/2" do
    test "gives the document and the options with what is left of the limit" do
      assert {doc, result_opts} =
               Inspect.Any.inspect(%Module1{a: 1, c: 2}, %Inspect.Opts{limit: 10})

      assert format_doc(doc) ==
               "%Hologram.Test.Fixtures.ExJsConsistency.Elixir.Inspect.Any.Module1{c: 2, a: 1}"

      assert result_opts.limit == 8
    end

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "gives only the document of a native record" do
        term = :records.create(:nr, :point, [x: 1, y: 2], %{is_exported: true})

        assert Inspect.Any.inspect(term, %Inspect.Opts{}) == Kernel.inspect(term)
      end
    end

    test "raises UndefinedFunctionError for a type whose module isn't available" do
      assert_call_refused(
        {Inspect.Any, :inspect, [%{__struct__: Aaa.Ccc}, %Inspect.Opts{}]},
        {UndefinedFunctionError,
         "function Aaa.Ccc.__info__/1 is undefined (module Aaa.Ccc is not available)"}
      )
    end

    @tag skip: @skip_without_erlang_syntax
    test "prints a term that isn't a struct in Erlang syntax, whatever the options are" do
      for {term, expected} <- [
            {1, "1"},
            {%{__struct__: 1}, "\#{'__struct__' => 1}"},
            {"é", ~s'<<"é">>'}
          ],
          opts <- [%Inspect.Opts{}, []] do
        result =
          term
          |> wrap_term()
          |> Inspect.Any.inspect(opts)

        assert result == expected
      end
    end

    @tag skip: @skip_without_erlang_syntax
    test "gives the bytes of a term whose text isn't valid UTF-8" do
      result =
        :é
        |> wrap_term()
        |> Inspect.Any.inspect(%Inspect.Opts{})

      assert result == <<233>>
    end
  end
end
