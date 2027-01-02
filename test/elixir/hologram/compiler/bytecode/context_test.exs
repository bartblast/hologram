defmodule Hologram.Compiler.Bytecode.ContextTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.Context

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.UnsupportedError

  @function %{
    name: :"a'b",
    arity: 2,
    entry: 2,
    fail: 1,
    location: {~c"m.erl", 3},
    body: [{:move, {:x, 0}, {:x, 1}}, {:label, 4}, :return]
  }

  @other_function %{
    @function
    | name: :g,
      arity: 0,
      entry: 6,
      fail: 5,
      location: nil,
      body: [:return]
  }

  @beam_file %BeamFile{
    module: :"m\"n",
    exports: MapSet.new(),
    functions: [@function, @other_function]
  }

  setup do
    [context: for_function(new(@beam_file), @function)]
  end

  test "names_modules?/1 is true for an Elixir-named module only" do
    assert names_modules?(new(%{@beam_file | module: MyModule}))
    refute names_modules?(new(@beam_file))
  end

  test "new/1 names no BIF stub" do
    beam_file = %{@beam_file | module: :erlang, functions: [%{@function | name: :abs, arity: 1}]}

    assert new(beam_file).functions == %{}
  end

  describe "server_only?/2" do
    test "holds the functions of CallGraph.server_only_mfas/0 by default", %{context: context} do
      assert server_only?(context, {Hologram.DB, :sql, 1})
      refute server_only?(context, {:aaa, :bbb, 1})
    end

    test "holds only the given functions" do
      context = new(@beam_file, MapSet.new(), MapSet.new([{:aaa, :bbb, 1}]))

      assert server_only?(context, {:aaa, :bbb, 1})
      refute server_only?(context, {:aaa, :bbb, 2})
      refute server_only?(context, {Hologram.DB, :sql, 1})
    end
  end

  describe "waiting_port?/2" do
    test "holds the functions of CallGraph.waitable_ported_mfas/0 by default", %{context: context} do
      assert waiting_port?(context, {:erlang, :is_process_alive, 1})
      assert waiting_port?(context, {:file, :read_file, 1})
      refute waiting_port?(context, {:aaa, :bbb, 1})
    end

    test "holds only the given functions" do
      no_mfas = MapSet.new()
      waiting_ports = MapSet.new([{:aaa, :bbb, 1}])
      context = new(@beam_file, no_mfas, no_mfas, waiting_ports)

      assert waiting_port?(context, {:aaa, :bbb, 1})
      refute waiting_port?(context, {:aaa, :bbb, 2})
      refute waiting_port?(context, {:erlang, :is_process_alive, 1})
    end
  end

  describe "for_function/2" do
    test "sets the function's fields", %{context: context} do
      assert %{
               module: :"m\"n",
               function: :"a'b",
               arity: 2,
               entry: 2,
               fail: 1,
               location: {~c"m.erl", 3},
               head_location: {~c"m.erl", 3},
               catch: nil
             } = context

      assert context.labels == MapSet.new([2, 4])
      assert context.functions == %{{:"a'b", 2} => "f0", {:g, 0} => "f1"}
    end

    test "resets the per-function fields and keeps the constants", %{context: context} do
      {_name, with_register} = operand(context, {:x, 3})
      {_name, with_constant} = constant(with_register, :ok)
      {_js, with_jump} = jump(with_constant, 4)

      next =
        with_jump
        |> local("h")
        |> put_site(:return)
        |> put_site(:return)
        |> set_catch("throw error;")
        |> in_group([@function, @other_function], 8)
        |> for_function(@other_function)

      assert next.registers == MapSet.new()
      assert next.locals == MapSet.new()
      assert next.labels == MapSet.new([6])
      assert next.last_label == 6
      assert next.group == %{}
      assert next.catch == nil
      assert next.jumps? == false
      assert next.location == nil
      assert next.location_counts == %{}
      assert next.site == 0
      assert next.constants == %{ok: {"c0", ~s/Type.atom("ok")/}}
    end

    test "tells whether the function has a try or a catch", %{context: context} do
      for opcode <- [:catch, :try] do
        function = %{@other_function | body: [{opcode, {:y, 0}, {:f, 6}} | @other_function.body]}
        with_catch = for_function(context, function)

        assert with_catch.catches?
        refute for_function(with_catch, @other_function).catches?
      end
    end

    test "tells whether a pausable function without a try or a catch calls itself", %{
      context: context
    } do
      self_call = {:call, 0, {:"m\"n", :g, 0}}
      calling_itself = %{@other_function | body: [self_call | @other_function.body]}

      assert for_function(context, calling_itself, :pausable).self_calls?

      refute for_function(context, calling_itself, :plain).self_calls?

      with_try = %{calling_itself | body: [{:try, {:y, 0}, {:f, 6}} | calling_itself.body]}
      refute for_function(context, with_try, :pausable).self_calls?

      for other_call <- [
            {:call_only, 0, {:"m\"n", :g, 0}},
            {:call_last, 0, {:"m\"n", :g, 0}, 1},
            {:call_ext, 0, {:extfunc, :"m\"n", :g, 0}},
            {:call, 2, {:"m\"n", :"a'b", 2}}
          ] do
        function = %{@other_function | body: [other_call | @other_function.body]}
        refute for_function(context, function, :pausable).self_calls?
      end

      refute for_function(context, @other_function, :pausable).self_calls?
    end
  end

  test "for_function/3 keeps the stacktraces? field", %{context: context} do
    assert context.stacktraces?

    next = for_function(%{context | stacktraces?: false}, @other_function, :pausable)
    assert next.stacktraces? == false
  end

  describe "in_group/3" do
    setup %{context: context} do
      [group_context: in_group(context, [@function, @other_function], 8)]
    end

    test "sets the group", %{group_context: context} do
      assert context.group == %{{:"a'b", 2} => 2, {:g, 0} => 6}
    end

    test "makes the entries of the members labels a jump can target", %{
      context: context,
      group_context: group_context
    } do
      assert group_context.labels == MapSet.put(context.labels, 6)

      assert {"{label = 6; continue body;}", %{jumps?: true}} = jump(group_context, 6)
    end

    test "starts new labels above the given one", %{group_context: context} do
      {first, first_context} = resume_label(context)
      {second, _second_context} = new_label(first_context)

      assert {first, second} == {9, 10}
    end

    test "keeps the numbers of the labels", %{context: context} do
      # The labels of the members start at 1 together, so those of this one start later.
      member_context =
        context
        |> for_function(@other_function, :pausable)
        |> in_group([@function, @other_function], 8)

      assert label_js(member_context, @other_function.entry) == "6"
      assert label_js(member_context, @function.entry) == "2"
    end

    test "tells whether a member calls a member in a non-tail call", %{context: context} do
      module = :"m\"n"

      # The flag is the same in the context of every member, whichever of them makes the call.
      for callee <- [{module, :"a'b", 2}, {module, :g, 0}],
          caller <- [@function, @other_function] do
        calling = %{caller | body: [{:call, elem(callee, 2), callee} | caller.body]}

        members =
          Enum.map(
            [@function, @other_function],
            &if(&1.name == caller.name, do: calling, else: &1)
          )

        for member <- members do
          member_context = for_function(context, member, :pausable)
          assert in_group(member_context, members, 8).self_calls?
        end
      end

      for other_call <- [
            {:call_only, 2, {module, :"a'b", 2}},
            {:call_last, 2, {module, :"a'b", 2}, 1},
            {:call_ext, 2, {:extfunc, module, :"a'b", 2}},
            {:call, 1, {module, :h, 1}}
          ] do
        caller = %{@other_function | body: [other_call | @other_function.body]}

        refute in_group(context, [@function, caller], 8).self_calls?
      end
    end
  end

  test "catches?/1" do
    for opcode <- [:catch, :try] do
      assert catches?(%{@function | body: [{opcode, {:y, 0}, {:f, 6}} | @function.body]})
    end

    refute catches?(@function)
  end

  test "put_call/2 records each call once, for the current function only", %{context: context} do
    with_calls =
      context
      |> put_call({:erlang, :apply, 3})
      |> put_call({:local, {:g, 0}})
      |> put_call({:erlang, :apply, 3})

    assert with_calls.calls == MapSet.new([{:erlang, :apply, 3}, {:local, {:g, 0}}])
    assert for_function(with_calls, @other_function).calls == MapSet.new()
  end

  describe "put_alias/2" do
    setup %{context: context} do
      [elixir_context: %{context | module: MyModule}]
    end

    test "records an Elixir alias as a named module", %{elixir_context: context} do
      assert put_alias(context, MyOtherModule).calls == MapSet.new([{:module, MyOtherModule}])
    end

    test "records no other atom", %{elixir_context: context} do
      assert put_alias(context, :ok).calls == MapSet.new()
    end

    test "records the module's own alias", %{elixir_context: context} do
      assert put_alias(context, MyModule).calls == MapSet.new([{:module, MyModule}])
    end

    test "records nothing in an Erlang module", %{context: context} do
      assert put_alias(context, MyOtherModule).calls == MapSet.new()
    end
  end

  test "put_lambda/3 names each lambda once, for the whole module, in the order of first use", %{
    context: context
  } do
    lambda1 = {:"-f/1-fun-0-", 2, 1, 7}
    lambda2 = {:g, 0, 0, 7}

    assert {"l0", context} = put_lambda(context, lambda1, "f1")
    assert {"l0", context} = put_lambda(context, lambda1, "f1")

    assert {"l1", context} =
             context
             |> for_function(@other_function)
             |> put_lambda(lambda2, "f2")

    assert {"l0", context} = put_lambda(context, lambda1, "f1")

    assert context.lambdas == %{lambda1 => {"l0", "f1"}, lambda2 => {"l1", "f2"}}
  end

  describe "operand/2" do
    test "registers", %{context: context} do
      {names, context} =
        Enum.map_reduce(
          [{:x, 3}, {:y, 0}, {:fr, 1}, {:tr, {:x, 4}, {:t_integer, :any}}],
          context,
          &operand(&2, &1)
        )

      assert names == ["x3", "y0", "fr1", "x4"]
      assert context.registers == MapSet.new([{:x, 3}, {:y, 0}, {:fr, 1}, {:x, 4}])
    end

    test "constants", %{context: context} do
      {names, context} =
        Enum.map_reduce(
          [{:atom, :ok}, {:integer, 1}, {:float, 1.0}, {:literal, {1}}, nil],
          context,
          &operand(&2, &1)
        )

      assert names == ["c0", "c1", "c2", "c3", "c4"]

      assert context.constants == %{
               :ok => {"c0", ~s/Type.atom("ok")/},
               1 => {"c1", "1"},
               1.0 => {"c2", "Type.float(1.0)"},
               {1} => {"c3", "Type.tuple([1])"},
               [] => {"c4", "Type.list([])"}
             }

      assert context.registers == MapSet.new()
    end

    test "other shapes raise ArgumentError", %{context: context} do
      assert_raise ArgumentError, "not a register or constant operand: {:f, 4}", fn ->
        operand(context, {:f, 4})
      end
    end
  end

  describe "constant/2" do
    test "interns each term once, in first-use order", %{context: context} do
      {first, after_first} = constant(context, :a)
      {second, after_second} = constant(after_first, [1, 2])
      {again, after_again} = constant(after_second, :a)

      assert {first, second, again} == {"c0", "c1", "c0"}
      assert after_again.constant_order == [[1, 2], :a]
      assert map_size(after_again.constants) == 2
    end

    test "records the calls of a new and of an already interned term", %{context: context} do
      term = {:a, [(&:lists.last/1) | &:maps.keys/1]}
      calls = MapSet.new([{:lists, :last, 1}, {:maps, :keys, 1}])

      {_name, after_first} = constant(context, term)
      assert after_first.calls == calls

      next = for_function(after_first, @other_function)
      {_name, after_second} = constant(next, term)

      assert next.calls == MapSet.new()
      assert after_second.calls == calls
    end

    test "records the alias atoms of a term", %{context: context} do
      elixir_context = %{context | module: MyModule}
      term = %{__struct__: MyStruct, value: {:ok, [MyOtherModule]}}

      {_name, new_context} = constant(elixir_context, term)

      assert new_context.calls == MapSet.new([{:module, MyStruct}, {:module, MyOtherModule}])
    end

    test "records a call to :re.import/1 for a regex with the E modifier", %{context: context} do
      {_name, new_context} = constant(context, ~r/abc/E)

      assert new_context.calls == MapSet.new([{:re, :import, 1}])
    end

    test "records a call to :re.import/1 for an exported pattern nested in a term", %{
      context: context
    } do
      pattern = ~r/abc/E.re_pattern

      for term <- [[:a, pattern], {:ok, pattern}, %{key: pattern}] do
        {_name, new_context} = constant(context, term)

        assert new_context.calls == MapSet.new([{:re, :import, 1}])
      end
    end

    test "records the call to :re.import/1 of an already interned regex", %{context: context} do
      regex = ~r/abc/E

      {_name, after_first} = constant(context, regex)
      next = for_function(after_first, @other_function)
      {_name, after_second} = constant(next, regex)

      assert next.calls == MapSet.new()
      assert after_second.calls == MapSet.new([{:re, :import, 1}])
    end

    test "records no call to :re.import/1 for a term that is no exported pattern", %{
      context: context
    } do
      for term <- [:re_exported_pattern, {:re_exported_pattern, "abc"}, {:a, 1, 2, 3, 4}] do
        {_name, new_context} = constant(context, term)

        assert new_context.calls == MapSet.new()
      end
    end

    test "raises UnsupportedError naming the literal and the function", %{context: context} do
      pid = self()

      assert_raise UnsupportedError,
                   "the bytecode compiler can't compile the literal #{inspect(pid)} yet, " <>
                     ~s/in :"m\\"n"."a'b"\/2/,
                   fn -> constant(context, pid) end
    end
  end

  test "pausable?/2" do
    context = new(@beam_file, MapSet.new([{:m, :a, 1}]))

    assert pausable?(context, {:m, :a, 1})
    refute pausable?(context, {:m, :a, 2})
    refute pausable?(new(@beam_file), {:m, :a, 1})
  end

  test "register/2", %{context: context} do
    assert {"x0", %{registers: registers}} = register(context, {:x, 0})
    assert registers == MapSet.new([{:x, 0}])
  end

  test "local/2", %{context: context} do
    assert local(context, "h").locals == MapSet.new(["h"])
  end

  describe "jump/2" do
    test "to the fail label raises function_clause with the arguments and the head line",
         %{context: context} do
      assert {~s/return Interpreter.raiseFunctionClause(m, "a'b", [x0, x1], "m.erl", 3);/,
              %{jumps?: false}} = jump(%{context | location: {~c"m.erl", 9}}, 1)
    end

    test "to the fail label of a function with arity 0 and no head location",
         %{context: context} do
      assert {~s/return Interpreter.raiseFunctionClause(m, "g", []);/, _context} =
               jump(for_function(context, @other_function), 5)
    end

    test "to the fail label of a module without a source file", %{context: context} do
      assert {~s/return Interpreter.raiseFunctionClause(m, "a'b", [x0, x1], "m\\"n.erl", 3);/,
              _context} = jump(%{context | head_location: {[], 3}}, 1)
    end

    test "to the fail label with client stacktraces off gives no file or line",
         %{context: context} do
      assert {~s/return Interpreter.raiseFunctionClause(m, "a'b", [x0, x1]);/, _context} =
               jump(%{context | stacktraces?: false}, 1)
    end

    test "to a body label or the entry", %{context: context} do
      assert {"{label = 4; continue body;}", %{jumps?: true}} = jump(context, 4)
      assert {"{label = 2; continue body;}", %{jumps?: true}} = jump(context, 2)
    end

    test "to a label of a later function gives its number in the function", %{context: context} do
      later = %{@other_function | body: [{:label, 8}, :return]}

      assert {"{label = 4; continue body;}", _context} = jump(for_function(context, later), 8)
    end

    test "to label 0 or a label outside the function raises ArgumentError", %{context: context} do
      for label <- [0, 6] do
        assert_raise ArgumentError, ~s/no label #{label} in :"m\\"n"."a'b"\/2/, fn ->
          jump(context, label)
        end
      end
    end
  end

  describe "jump_statements/2" do
    test "gives a jump without braces", %{context: context} do
      assert {"label = 4; continue body;", %{jumps?: true}} = jump_statements(context, 4)
    end

    test "gives the raise of function_clause for the fail label", %{context: context} do
      assert jump_statements(context, 1) == jump(context, 1)
    end
  end

  describe "label_js/2" do
    test "numbers the labels of the module's first function as the BEAM does", %{
      context: context
    } do
      assert Enum.map([1, 2, 4], &label_js(context, &1)) == ["1", "2", "4"]
    end

    test "numbers the labels of a later function like those of the first", %{context: context} do
      later_context = for_function(context, @other_function)

      assert Enum.map([5, 6, 8], &label_js(later_context, &1)) == ["1", "2", "4"]
    end

    test "raises ArgumentError for a label below the func_info label", %{context: context} do
      later_context = for_function(context, @other_function)

      assert_raise ArgumentError,
                   ~s/label 4 is below the func_info label 5 in :"m\\"n".g\/0/,
                   fn -> label_js(later_context, 4) end
    end
  end

  test "local_function/2", %{context: context} do
    assert local_function(context, {:"m\"n", :g, 0}) == "f1"
  end

  describe "location_js/1" do
    test "with no location", %{context: context} do
      assert location_js(%{context | location: nil}) ==
               "Interpreter.setFrameLocation(null, null);\n"

      assert location_js(%{context | location: nil, site: 2}) ==
               "Interpreter.setFrameLocation(null, null, 2);\n"
    end

    test "with a location", %{context: context} do
      assert location_js(context) == ~s/Interpreter.setFrameLocation("m.erl", 3);\n/

      assert location_js(%{context | site: 2}) ==
               ~s/Interpreter.setFrameLocation("m.erl", 3, 2);\n/
    end

    test "with a module without a source file", %{context: context} do
      assert location_js(%{context | location: {[], 3}}) ==
               ~s/Interpreter.setFrameLocation("m\\"n.erl", 3);\n/
    end

    test "with client stacktraces off", %{context: context} do
      assert location_js(%{context | stacktraces?: false}) == []
      assert location_js(%{context | location: nil, stacktraces?: false}) == []
    end
  end

  describe "tail_call_js/1" do
    test "with no location", %{context: context} do
      assert tail_call_js(%{context | location: nil}) ==
               "Interpreter.markTailCall(null, null);\n"

      assert tail_call_js(%{context | location: nil, site: 2}) ==
               "Interpreter.markTailCall(null, null, 2);\n"
    end

    test "with a location", %{context: context} do
      assert tail_call_js(context) == ~s/Interpreter.markTailCall("m.erl", 3);\n/

      assert tail_call_js(%{context | site: 2}) ==
               ~s/Interpreter.markTailCall("m.erl", 3, 2);\n/
    end

    test "with a module without a source file", %{context: context} do
      assert tail_call_js(%{context | location: {[], 3}}) ==
               ~s/Interpreter.markTailCall("m\\"n.erl", 3);\n/
    end

    test "with client stacktraces off", %{context: context} do
      assert tail_call_js(%{context | stacktraces?: false}) == []
      assert tail_call_js(%{context | location: nil, stacktraces?: false}) == []
    end
  end

  describe "put_site/2" do
    @call {:call, 1, {:m, :g, 1}}
    @bif_call {:call_ext, 1, {:extfunc, :erlang, :list_to_atom, 1}}

    # Returns the sites of the given instructions, where a {:line, line} moves to that line.
    defp sites(context, instructions) do
      {sites, _context} =
        Enum.flat_map_reduce(instructions, context, fn
          {:line, line}, acc ->
            {[], %{acc | location: line && {~c"m.erl", line}}}

          instruction, acc ->
            next = put_site(acc, instruction)
            {[next.site], next}
        end)

      sites
    end

    test "numbers the instructions with the same location", %{context: context} do
      instructions = [
        {:line, 3},
        :return,
        :return,
        {:line, 4},
        :return,
        {:line, nil},
        :return,
        {:line, 3},
        :return,
        {:line, nil},
        :return
      ]

      assert sites(context, instructions) == [0, 1, 0, 0, 2, 1]
    end

    test "gives a BIF call the site of the call right before it", %{context: context} do
      for call <- [
            @call,
            {:call_ext, 1, {:extfunc, :m2, :g, 1}},
            {:call_ext, 2, {:extfunc, :erlang, :apply, 2}},
            {:call_fun, 1},
            {:call_fun2, {:f, 1}, 1, {:x, 0}},
            {:apply, 1}
          ],
          bif_call <- [
            @bif_call,
            {:call_ext_last, 1, {:extfunc, :erlang, :error, 1}, 0},
            {:call_ext_only, 1, {:extfunc, :erlang, :error, 1}}
          ] do
        assert sites(context, [:return, call, bif_call, :return]) == [0, 1, 1, 3]
      end
    end

    test "gives a BIF call a site of its own after anything else", %{context: context} do
      assert sites(context, [@call, :return, @bif_call]) == [0, 1, 2]
      assert sites(context, [@call, @bif_call, @bif_call]) == [0, 0, 2]
      assert sites(context, [{:call_only, 1, {:m, :g, 1}}, @bif_call]) == [0, 1]
      assert sites(context, [:return, @call, {:line, 9}, @bif_call]) == [0, 1, 0]
    end

    test "gives other instructions right after a call a site of their own", %{context: context} do
      assert sites(context, [@call, @call]) == [0, 1]
      assert sites(context, [@call, {:bif, :hd, {:f, 0}, [x: 0], {:x, 0}}]) == [0, 1]
      assert sites(context, [@call, {:call_ext, 2, {:extfunc, :erlang, :apply, 2}}]) == [0, 1]
    end

    test "starts over in the next function", %{context: context} do
      next =
        context
        |> put_site(@call)
        |> for_function(@other_function)

      assert put_site(%{next | location: context.location}, @bif_call).site == 0
      assert next.previous_call == nil
    end
  end

  describe "resume_label/1" do
    test "gives new labels above the function's labels", %{context: context} do
      {first, first_context} = resume_label(context)
      {second, second_context} = resume_label(first_context)

      assert {first, second} == {5, 6}
      assert second_context.resume_labels == [6, 5]
      assert second_context.labels == context.labels
    end

    test "starts over in the next function", %{context: context} do
      {_label, with_label} = resume_label(context)
      next = for_function(with_label, @other_function)

      assert next.resume_labels == []
      assert {7, _context} = resume_label(next)
    end
  end

  describe "new_label/1" do
    test "gives new labels above the function's labels, which code can jump to", %{
      context: context
    } do
      {first, first_context} = new_label(context)
      {second, second_context} = resume_label(first_context)
      {third, third_context} = new_label(second_context)

      assert {first, second, third} == {5, 6, 7}
      assert third_context.resume_labels == [6]
      assert third_context.labels == MapSet.union(context.labels, MapSet.new([5, 7]))

      assert {"{label = 7; continue body;}", %{jumps?: true}} = jump(third_context, 7)
    end

    test "starts over in the next function", %{context: context} do
      {_label, with_label} = new_label(context)

      assert {7, _context} =
               with_label
               |> for_function(@other_function)
               |> new_label()
    end
  end

  describe "return_js/2" do
    test "in a plain function", %{context: context} do
      js = return_js(%{context | mode: :plain}, "x0")
      assert IO.iodata_to_binary(js) == "return x0;"
    end

    test "in a pausable function", %{context: context} do
      js = return_js(%{context | mode: :pausable}, "x0")
      assert IO.iodata_to_binary(js) == "X[0] = x0; return S.pop();"
    end

    test "in a pausable function that calls itself", %{context: context} do
      self_context = %{context | mode: :pausable, self_calls?: true}
      go_on_js = "if (S[S.length - 1] === p) { S.pop(); label = l; continue body; }"

      js = return_js(self_context, "x0")
      assert IO.iodata_to_binary(js) == "{ const l = S.pop(); #{go_on_js} X[0] = x0; return l; }"

      call_js = return_js(self_context, ["f1(", "x0", ")"])

      assert IO.iodata_to_binary(call_js) ==
               "x0 = f1(x0); { const l = S.pop(); #{go_on_js} X[0] = x0; return l; }"
    end
  end

  test "set_catch/2", %{context: context} do
    assert set_catch(context, "throw error;").catch == "throw error;"
  end
end
