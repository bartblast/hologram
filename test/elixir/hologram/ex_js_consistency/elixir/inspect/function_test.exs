defmodule Hologram.ExJsConsistency.Elixir.Inspect.FunctionTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/function_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the text, whatever the options are" do
      term = &String.trim/1

      assert Inspect.Function.inspect(term, %Inspect.Opts{}) == "&String.trim/1"
      assert Inspect.Function.inspect(term, nil) == "&String.trim/1"
    end

    test "raises ArgumentError for a term of another type" do
      for term <- [:a | Map.values(identifier_fixtures())] do
        assert_call_refused(
          {Inspect.Function, :inspect, [term, %Inspect.Opts{}]},
          {ArgumentError, build_argument_error_msg(1, "not a fun")},
          [{:erlang, :fun_info, [term]}, {Inspect.Function, :inspect, 2}]
        )
      end
    end
  end
end
