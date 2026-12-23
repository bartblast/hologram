defmodule Hologram.Compiler.Bytecode.OtpTargetsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.OtpTargets
  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.OtpBehaviours

  # The targets of f/2 with the given Erlang code as its body, which can use its params A and B and the
  # record my_record.
  defp targets(code) do
    source = """
    -module(otp_targets_test).
    -export([f/2]).
    -record(my_record, {field_1, field_2, field_3}).
    f(A, B) -> #{code}.
    """

    beam_file =
      source
      |> compile_erlang()
      |> BeamFile.read()

    beam_file.functions
    |> Enum.find(&(&1.name == :f))
    |> Map.fetch!(:body)
    |> list()
  end

  # An Erlang call of a start function with the given code as the argument that holds the module.
  defp start_call({module, function, arity}, index, argument) do
    args =
      "A"
      |> List.duplicate(arity)
      |> List.replace_at(index, argument)
      |> Enum.join(", ")

    "'#{module}':#{function}(#{args})"
  end

  describe "list/1, calls that start a server" do
    test "each start function" do
      for {mfa, {index, kind}} <- OtpBehaviours.start_functions() do
        argument = if kind == :new_handler, do: "{my_server, B}", else: "my_server"

        # A tail call and one that isn't
        for template <- ["CALL", "{ok, CALL}", "B ! x, CALL"] do
          code = String.replace(template, "CALL", start_call(mfa, index, argument))
          assert {mfa, targets(code)} == {mfa, [{:otp, :my_server}]}
        end
      end
    end

    test "server with a registered name" do
      assert targets("gen_server:start_link({local, my_name}, my_server, A, [])") ==
               [{:otp, :my_server}]

      assert targets("gen_server:start_link({local, B}, my_server, A, [])") ==
               [{:otp, :my_server}]

      # What gen_server:start_link({local, ?MODULE}, ?MODULE, [], []) compiles to
      assert targets("gen_server:start_link({local, my_server}, my_server, [], [])") ==
               [{:otp, :my_server}]
    end

    test "Elixir module" do
      assert targets("gen_server:start_link('Elixir.MyServer', A, [])") == [{:otp, MyServer}]
    end

    test "gen_event handler with an id" do
      for handler <- ["{my_handler, B}", "{my_handler, 1}"] do
        assert targets("gen_event:add_handler(A, #{handler}, B)") == [{:otp, :my_handler}]
      end
    end

    test "new handler of a swap" do
      for new_handler <- [
            "{my_handler, B}",
            "{my_handler, []}",
            "{{my_handler, 1}, B}",
            "{{my_handler, B}, []}",
            "{{my_handler, 1}, []}"
          ] do
        assert targets("gen_event:swap_handler(A, {old_handler, []}, #{new_handler})") ==
                 [{:otp, :my_handler}]
      end
    end

    test "module or handler from a variable" do
      assert targets("gen_server:start_link(A, my_arg, [])") == []
      assert targets("gen_server:start_link({local, my_name}, A, my_arg, [])") == []
      assert targets("gen_event:add_handler(my_manager, {A, my_id}, B)") == []
      assert targets("gen_event:swap_handler(A, {old_handler, []}, B)") == []
    end

    test "tuple where only a module can be" do
      assert targets("gen_server:start_link({my_server, 1}, A, B)") == []
    end

    test "atom that only names a server module" do
      assert targets("my_server") == []
      assert targets("{my_server, A}") == []
      assert targets("gen_server:call(my_server, A)") == []
      assert targets("gen_server:start(A, B)") == []
      assert targets("my_server:start_link(my_server, A, [])") == []
      assert targets("proc_lib:start_link(my_server, init, [A])") == []
    end
  end

  describe "list/1, child specs" do
    @start_function [{:my_child, :start_link, 1}]

    test "literal map" do
      assert targets("\#{id => my_id, start => {my_child, start_link, [1]}}") == @start_function
    end

    test "literal 6-tuple" do
      for restart <- OtpBehaviours.restarts() do
        code = "{my_id, {my_child, start_link, [1]}, #{restart}, 5000, worker, [my_child]}"
        assert targets(code) == @start_function
      end
    end

    test "literal in the result of init/1" do
      map = "\#{id => id_1, start => {child_1, start_link, []}}"
      tuple = "{id_2, {child_2, start_link, [1, 2]}, permanent, 5000, worker, [child_2]}"

      assert targets("{ok, {{one_for_one, 1, 5}, [#{map}, #{tuple}]}}") == [
               {:child_1, :start_link, 0},
               {:child_2, :start_link, 2}
             ]
    end

    test "literal in a list or a tuple built at runtime" do
      spec = "\#{id => my_id, start => {my_child, start_link, [1]}}"

      assert targets("[A, #{spec}]") == @start_function
      assert targets("[#{spec} | A]") == @start_function
      assert targets("{A, #{spec}}") == @start_function
      assert targets("\#{a => A, specs => [#{spec}]}") == @start_function
    end

    test "literal in a record updated at runtime" do
      spec = "\#{id => my_id, start => {my_child, start_link, [1]}}"
      assert targets("A#my_record{field_1 = #{spec}, field_2 = B}") == @start_function
    end

    # OTP 28 has no native records, so the instruction is written out.
    test "literal in a native record" do
      spec = %{id: :my_id, start: {:my_child, :start_link, [1]}}
      fields_values = [{:atom, :field_1}, {:literal, spec}, {:atom, :field_2}, {:x, 0}]

      instruction =
        {:put_record, {:f, 0}, {:atom, :my_record}, nil, {:x, 0}, {:list, fields_values}}

      assert list([instruction]) == @start_function
    end

    test "literal in a table that the code looks up" do
      map = "\#{id => id_1, start => {child_1, start_link, []}}"
      tuple = "{id_2, {child_2, start_link, [1]}, permanent, 5000, worker, [child_2]}"
      expected = [{:child_1, :start_link, 0}, {:child_2, :start_link, 1}]

      assert targets("element(A, {#{map}, #{tuple}})") == expected

      # The order of a map's keys can differ between runs.
      assert "maps:get(A, \#{x => #{map}, y => #{tuple}})"
             |> targets()
             |> Enum.sort() == expected
    end

    test "literal that a BIF returns" do
      spec = "\#{id => my_id, start => {my_child, start_link, [1]}}"

      assert targets("min(A, #{spec})") == @start_function
      assert targets("max(A, #{spec})") == @start_function
    end

    test "literal that a fun uses" do
      spec = "\#{id => my_id, start => {my_child, start_link, [1]}}"

      # erlc copies a spec used directly into the fun's own function.
      code = """
      {Spec, _} = case A of 1 -> {#{spec}, 1}; 2 -> {#{spec}, B} end,
      fun(X) -> {X, Spec, B} end
      """

      assert code
             |> targets()
             |> Enum.uniq() == @start_function
    end

    test "literal in another one" do
      inner = "\#{id => id_1, start => {child_1, start_link, []}}"
      start = "{child_2, start_link, [#{inner}]}"
      expected = [{:child_2, :start_link, 1}, {:child_1, :start_link, 0}]

      assert targets("\#{id => id_2, start => #{start}}") == expected
      assert targets("{id_2, #{start}, permanent, 5000, worker, [child_2]}") == expected
    end

    test "map built at runtime" do
      for start <- [
            "{my_child, start_link, [A]}",
            "{my_child, start_link, [{A, B}]}",
            "{my_child, start_link, [self()]}",
            "{my_child, start_link, [fun() -> A end]}"
          ] do
        assert targets("\#{id => my_id, start => #{start}}") == @start_function
      end

      assert targets("\#{id => A, start => {my_child, start_link, [1]}}") == @start_function
    end

    test "start function built before a record update" do
      code = """
      Start = {my_child, start_link, [A]},
      Record = A#my_record{field_1 = B},
      {Record, \#{id => my_id, start => Start}}
      """

      assert targets(code) == @start_function

      # Here the test for the record comes before the start function is built.
      assert targets("case A of #my_record{} -> #{code} end") == @start_function
    end

    test "map update" do
      assert targets("A\#{start := {my_child, start_link, [B]}}") == @start_function
      assert targets("A\#{start => {my_child, start_link, [1]}}") == @start_function
    end

    test "6-tuple built at runtime" do
      for code <- [
            "{my_id, {my_child, start_link, [A]}, permanent, 5000, worker, [my_child]}",
            "{A, {my_child, start_link, [1]}, temporary, 5000, worker, [my_child]}",
            "{A, {my_child, start_link, [A]}, transient, B, worker, [my_child]}"
          ] do
        assert targets(code) == @start_function
      end
    end

    test "start function that starts a server itself" do
      server = {:otp, :my_server}

      for args <- ["[{local, my_name}, my_server, [], []]", "[{local, A}, my_server, B, []]"] do
        start = "{gen_server, start_link, #{args}}"
        expected = [{:gen_server, :start_link, 4}, server]

        assert targets("\#{id => my_id, start => #{start}}") == expected
        assert targets("{my_id, #{start}, permanent, 5000, worker, [my_server]}") == expected
      end

      assert targets("\#{id => my_id, start => {gen_server, start_link, [A, my_arg, []]}}") ==
               [{:gen_server, :start_link, 3}]
    end

    test "start function that runs the function its args name" do
      for {start, function} <- [
            {"{proc_lib, start_link, [my_server, init, [1, 2]]}", {:my_server, :init, 2}},
            {"{proc_lib, start_link, [my_server, init, [A, 2]]}", {:my_server, :init, 2}},
            {"{proc_lib, start_link, [my_server, init, [A], 5000]}", {:my_server, :init, 1}},
            {"{'Elixir.Agent', update, [A, my_server, init, [B]]}", {:my_server, :init, 2}},
            {"{'Elixir.Task', start_link, ['Elixir.MyTask', run, []]}", {MyTask, :run, 0}}
          ] do
        assert [{_module, _function, _arity}, ^function] =
                 targets("\#{id => 1, start => #{start}}")

        assert [{_module, _function, _arity}, ^function] =
                 targets("{1, #{start}, permanent, 5000, worker, []}")
      end
    end

    test "start function whose args don't name the function to run" do
      for args <- [
            "[A, init, [1]]",
            "[my_server, A, [1]]",
            "[my_server, init, A]",
            "[my_server, init, [1 | A]]"
          ] do
        assert targets("\#{id => 1, start => {proc_lib, start_link, #{args}}}") ==
                 [{:proc_lib, :start_link, 3}]
      end
    end

    test "several child specs built at runtime" do
      map = "\#{id => id_1, start => {child_1, start_link, [A]}}"
      tuple = "{id_2, {child_2, start_link, [A, B]}, permanent, 5000, worker, [child_2]}"

      assert "{ok, {{one_for_one, 1, 5}, [#{map}, #{tuple}]}}"
             |> targets()
             |> Enum.sort() == [{:child_1, :start_link, 1}, {:child_2, :start_link, 2}]
    end

    test "start function that comes from a variable" do
      assert targets("\#{id => my_id, start => A}") == []
      assert targets("\#{id => my_id, start => {A, start_link, []}}") == []
      assert targets("\#{id => my_id, start => {my_child, A, []}}") == []
      assert targets("\#{id => my_id, start => {my_child, start_link, A}}") == []
      assert targets("\#{id => my_id, start => {my_child, start_link, [1 | A]}}") == []
    end

    test "data that isn't a child spec" do
      assert targets("{my_child, start_link, [A]}") == []
      assert targets("\#{id => my_id, mfa => {my_child, start_link, [A]}}") == []
      assert targets("{my_id, {my_child, start_link, [A]}, other, 5000, worker, []}") == []
      assert targets("{my_id, {my_child, start_link, [1]}, other, 5000, worker, []}") == []
      assert targets("{A, {my_child, start_link, [1]}, B, 5000, worker, []}") == []
      assert targets("[1 | 2]") == []
    end

    test "child spec the code only compares with" do
      spec = "{my_id, {my_child, start_link, []}, permanent, 5000, worker, []}"
      assert targets("case A of #{spec} -> B; _ -> A end") == []
      assert targets("case A of \#{#{spec} := V} -> V; _ -> B end") == []
    end
  end
end
