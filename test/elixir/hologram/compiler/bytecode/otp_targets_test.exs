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

  # An Erlang call of a function that takes a callback module, with the given code as the argument that
  # holds the module.
  defp start_call({module, function, arity}, index, argument) do
    args =
      "A"
      |> List.duplicate(arity)
      |> List.replace_at(index, argument)
      |> Enum.join(", ")

    "'#{module}':#{function}(#{args})"
  end

  describe "list/1, calls that take a callback module" do
    test "each function that takes a callback module" do
      for {mfa, {index, kind}} <- OtpBehaviours.callback_module_functions() do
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

    test "special process that hands sys a system message" do
      code = "receive {system, X, Y} -> sys:handle_system_msg(Y, X, A, my_process, [], B) end"
      assert targets(code) == [{:otp, :my_process}]
    end

    test "module or handler from a variable" do
      assert targets("sys:handle_system_msg(my_message, my_from, A, B, [], my_state)") == []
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

  describe "list/1, tuples that switch a running server to another module" do
    # A tuple of the table, with the given code as the element that holds the module and as each of the
    # other ones.
    defp switch_tuple({tag, size}, index, module, other) do
      elements =
        other
        |> List.duplicate(size - 2)
        |> List.insert_at(index - 1, module)
        |> Enum.join(", ")

      "{#{tag}, #{elements}}"
    end

    test "each tuple" do
      for {tuple, {index, _kind}} <- OtpBehaviours.switch_tuples(), other <- ["1", "A"] do
        code = switch_tuple(tuple, index, "my_server", other)

        for template <- ["TUPLE", "[TUPLE]", "[TUPLE | B]", "{next_state, s, B, [B, TUPLE]}"] do
          template_code = String.replace(template, "TUPLE", code)

          assert {template_code, targets(template_code)} ==
                   {template_code, [{:otp, :my_server}]}
        end
      end
    end

    test "literal result" do
      assert targets("{ok, s, d, [{push_callback_module, my_server}]}") == [{:otp, :my_server}]
      assert targets("{ok, s, d, {push_callback_module, my_server}}") == [{:otp, :my_server}]
    end

    test "tuple in a map" do
      assert targets("\#{actions => {push_callback_module, my_server}}") == [{:otp, :my_server}]
      assert targets("\#{{push_callback_module, my_server} => 1}") == [{:otp, :my_server}]
    end

    test "handler with an id" do
      for handler <- ["{my_handler, 1}", "{my_handler, B}"], other <- ["1", "A"] do
        assert targets("{swap_handler, #{other}, s, #{handler}, []}") == [{:otp, :my_handler}]

        assert targets("{swap_handler, reply, #{other}, s, #{handler}, []}") ==
                 [{:otp, :my_handler}]
      end
    end

    test "tuple where only a module can be" do
      for tag <- ["change_callback_module", "push_callback_module"] do
        assert targets("{#{tag}, {my_server, 1}}") == []
        assert targets("{#{tag}, {my_server, A}}") == []
      end
    end

    test "action given to gen_statem:enter_loop" do
      for action <- ["{push_callback_module, server_2}", "[{push_callback_module, server_2}, A]"] do
        assert "gen_statem:enter_loop(server_1, [], s, B, #{action})"
               |> targets()
               |> Enum.sort() == [{:otp, :server_1}, {:otp, :server_2}]
      end
    end

    test "module or tag in a register whose value is known" do
      assert targets("case A of my_server -> {change_callback_module, A}; _ -> B end") ==
               [{:otp, :my_server}]

      assert targets("case A of push_callback_module -> {A, my_server}; _ -> B end") ==
               [{:otp, :my_server}]
    end

    test "several in one result" do
      actions = "[{change_callback_module, server_1}, {push_callback_module, server_2}]"
      expected = [{:otp, :server_1}, {:otp, :server_2}]

      assert targets("{next_state, s, d, #{actions}}") == expected
      assert targets("{next_state, s, A, #{actions}}") == expected
    end

    test "tuple that is also shaped like a child spec" do
      assert targets("{swap_handler, reply, permanent, s, my_handler, []}") ==
               [{:otp, :my_handler}]

      assert targets("{swap_handler, A, permanent, s, my_handler, []}") == [{:otp, :my_handler}]

      start = "{my_child, start_link, [1]}"
      expected = [{:my_child, :start_link, 1}, {:otp, :my_handler}]

      assert targets("{swap_handler, #{start}, permanent, s, my_handler, []}") == expected

      # The start function is a literal in a tuple built at runtime.
      assert targets("{swap_handler, #{start}, permanent, A, my_handler, []}") == expected
    end

    test "Elixir module" do
      assert targets("{change_callback_module, 'Elixir.MyServer'}") == [{:otp, MyServer}]
      assert targets("{swap_handler, A, B, 'Elixir.MyHandler', []}") == [{:otp, MyHandler}]
    end

    test "module from a variable" do
      for {tuple, {index, _kind}} <- OtpBehaviours.switch_tuples() do
        code = switch_tuple(tuple, index, "A", "my_server")
        assert {code, targets(code)} == {code, []}
      end

      assert targets("{swap_handler, [], s, {A, my_id}, []}") == []
    end

    test "tag from a variable" do
      assert targets("{A, my_server}") == []
    end

    test "tag in a tuple of another size" do
      for other <- ["1", "A"] do
        assert targets("{change_callback_module, my_server, #{other}}") == []
        assert targets("{push_callback_module, my_server, #{other}}") == []
        assert targets("{swap_handler, #{other}, s, my_handler}") == []
        assert targets("{swap_handler, #{other}, 1, 2, my_handler, my_handler, []}") == []
      end

      assert targets("{change_callback_module}") == []
    end

    test "tag as a map key" do
      assert targets("\#{change_callback_module => my_server}") == []
      assert targets("\#{change_callback_module => my_server, a => A}") == []
      assert targets("A\#{push_callback_module => my_server}") == []
    end

    test "data that isn't such a tuple" do
      assert targets("{next_state, s, my_server, pop_callback_module}") == []
      assert targets("{pop_callback_module, my_server}") == []
      assert targets("[change_callback_module, my_server]") == []
      assert targets("{A, change_callback_module, my_server}") == []
      assert targets("{}") == []
    end

    test "tuple the code only matches or compares with" do
      assert targets("case A of {change_callback_module, my_server} -> B; _ -> A end") == []
      assert targets("case A of {swap_handler, _, _, my_handler, _} -> B; _ -> A end") == []
      assert targets("A =:= {change_callback_module, my_server}") == []
    end
  end
end
