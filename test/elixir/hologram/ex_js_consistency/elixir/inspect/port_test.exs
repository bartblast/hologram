defmodule Hologram.ExJsConsistency.Elixir.Inspect.PortTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/port_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the text, whatever the options are" do
      term = port("0.11")

      assert Inspect.Port.inspect(term, %Inspect.Opts{}) == "#Port<0.11>"
      assert Inspect.Port.inspect(term, nil) == "#Port<0.11>"
    end

    test "raises ArgumentError for a term of another type" do
      %{pid: pid, reference: reference} = identifier_fixtures()

      for term <- [:a, pid, reference] do
        assert_call_refused(
          {Inspect.Port, :inspect, [term, %Inspect.Opts{}]},
          {ArgumentError, build_argument_error_msg(1, "not a port")},
          [{:erlang, :port_to_list, [term]}, {Inspect.Port, :inspect, 2}]
        )
      end
    end
  end
end
