defmodule Hologram.ExJsConsistency.Elixir.Inspect.PIDTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/inspect/pid_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "inspect/2" do
    test "gives the text, whatever the options are" do
      term = pid("0.11.222")

      assert Inspect.PID.inspect(term, %Inspect.Opts{}) == "#PID<0.11.222>"
      assert Inspect.PID.inspect(term, nil) == "#PID<0.11.222>"
    end

    test "raises ArgumentError for a term of another type" do
      %{port: port, reference: reference} = identifier_fixtures()

      for term <- [:a, port, reference] do
        assert_call_refused(
          {Inspect.PID, :inspect, [term, %Inspect.Opts{}]},
          {ArgumentError, build_argument_error_msg(1, "not a pid")},
          [{:erlang, :pid_to_list, [term]}, {Inspect.PID, :inspect, 2}]
        )
      end
    end
  end
end
