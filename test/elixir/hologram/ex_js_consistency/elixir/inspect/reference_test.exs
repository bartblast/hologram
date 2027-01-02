defmodule Hologram.ExJsConsistency.Elixir.Inspect.ReferenceTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/reference_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the text, whatever the options are" do
      term = ref("0.1.1.3")

      assert Inspect.Reference.inspect(term, %Inspect.Opts{}) == "#Reference<0.1.1.3>"
      assert Inspect.Reference.inspect(term, nil) == "#Reference<0.1.1.3>"
    end

    test "raises ArgumentError for a term of another type" do
      %{pid: pid, port: port} = identifier_fixtures()

      for term <- [:a, pid, port] do
        assert_call_refused(
          {Inspect.Reference, :inspect, [term, %Inspect.Opts{}]},
          {ArgumentError, build_argument_error_msg(1, "not a reference")},
          [{:erlang, :ref_to_list, [term]}, {Inspect.Reference, :inspect, 2}]
        )
      end
    end
  end
end
