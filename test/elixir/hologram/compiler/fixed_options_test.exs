defmodule Hologram.Compiler.FixedOptionsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.FixedOptions

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR

  @caller {MyModule, :my_fun, 1}

  # Each guarded function whose args can be light, with the index of the arg that decides.
  @format_functions [
    {:io, :format, 1, 0},
    {:io, :format, 2, 0},
    {:io, :format, 3, 1},
    {:io, :fwrite, 1, 0},
    {:io, :fwrite, 2, 0},
    {:io, :fwrite, 3, 1},
    {:io_lib, :bformat, 2, 0},
    {:io_lib, :bfwrite, 2, 0},
    {:io_lib, :format, 2, 0},
    {:io_lib, :fwrite, 2, 0}
  ]

  @heavy_functions [
    {:erl_features, :info, 1},
    {:erl_features, :keywords, 1},
    {:erl_features, :long, 1},
    {:erl_features, :short, 1},
    {:io, :request, 1},
    {:io, :request, 2},
    {:io, :requests, 1},
    {:io, :requests, 2},
    {:io_lib, :bformat, 3},
    {:io_lib, :bfwrite, 3},
    {:io_lib, :build_text, 1},
    {:io_lib, :build_text, 2},
    {:io_lib, :bwrite, 2},
    {:io_lib, :format, 3},
    {:io_lib, :fwrite, 3},
    {:io_lib, :scan_format, 2},
    {:io_lib, :unscan_format, 1},
    {:io_lib, :write, 5},
    {:io_lib, :write_bin, 5},
    {:io_lib_format, :build, 1},
    {:io_lib_format, :build, 2},
    {:io_lib_format, :build_bin, 1},
    {:io_lib_format, :build_bin, 2},
    {:io_lib_format, :fwrite, 2},
    {:io_lib_format, :fwrite, 3},
    {:io_lib_format, :fwrite_bin, 2},
    {:io_lib_format, :fwrite_bin, 3},
    {:io_lib_format, :scan, 2},
    {:io_lib_format, :unscan, 1}
  ]

  defp code_signs(code, names \\ []) do
    code
    |> IR.for_code(%Context{module: MyModule})
    |> ir_signs(@caller, names)
  end

  defp fixed_call_signs({module, function, _arity}, args, from \\ @caller),
    do: call_signs(from, {:fixed, module}, {:fixed, function}, args)

  # The format as a binary, a charlist and an atom.
  defp format_forms(format) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    [format, String.to_charlist(format), String.to_atom(format)]
  end

  defp format_signs(format),
    do: fixed_call_signs({:io_lib, :format, 2}, [{:fixed, format}, :unknown])

  describe "call_signs/4, formats" do
    test "light" do
      for format <- [
            "",
            "plain text with a p and a P",
            "~s",
            "~w",
            "~W",
            "~ts",
            "~b",
            "~n",
            "~~",
            "~~p",
            "~c~e~f~g~B~x~X~+~#~i",
            "~10.5.0s",
            "~-10s",
            "~*.*.*s",
            # The p is the pad char.
            "~..ps"
          ],
          form <- format_forms(format) do
        assert {form, format_signs(form)} == {form, []}
      end
    end

    test "heavy" do
      for format <- [
            "~p",
            "~P",
            "~tp",
            "~lp",
            "~kp",
            "~Kp",
            "~tlp",
            "~10p",
            "~*p",
            "~-10.5p",
            "~10.5.*p",
            "~..pp",
            "~s and ~p",
            "~~~p"
          ],
          form <- format_forms(format) do
        assert {form, format_signs(form)} == {form, [option: :pretty_print]}
      end
    end

    test "invalid ones are heavy" do
      for format <- ["~", "~10", "~.", "~..", "~q", "~-", [?a | ?b], [?~ | ?s], 1, {}, <<1::1>>] do
        assert {format, format_signs(format)} == {format, [option: :pretty_print]}
      end
    end

    test "a charlist with chars above 255" do
      assert format_signs([0x2603, ?~, ?s]) == []
      assert format_signs([0x2603, ?~, ?p]) == [option: :pretty_print]
    end

    test "a charlist with other elements is heavy" do
      for element <- [%{control_char: ?p}, ~c"abc", "abc"] do
        assert {element, format_signs([element, ?~, ?s])} == {element, [option: :pretty_print]}
      end
    end
  end

  describe "call_signs/4, guarded functions" do
    test "guarded by the format" do
      for {module, function, arity, index} <- @format_functions do
        mfa = {module, function, arity}
        args = List.duplicate(:unknown, arity)

        light_args = List.replace_at(args, index, {:fixed, "~s"})
        assert {mfa, fixed_call_signs(mfa, light_args)} == {mfa, []}

        heavy_args = List.replace_at(args, index, {:fixed, "~p"})
        assert {mfa, fixed_call_signs(mfa, heavy_args)} == {mfa, [option: :pretty_print]}

        assert {mfa, fixed_call_signs(mfa, args)} == {mfa, [option: :pretty_print]}
      end
    end

    test "heavy whatever the args" do
      for {module, _function, arity} = mfa <- @heavy_functions do
        rule = if module == :erl_features, do: :unknown_feature, else: :pretty_print
        args = List.duplicate({:fixed, ~c"~s"}, arity)

        assert {mfa, fixed_call_signs(mfa, args)} == {mfa, [option: rule]}
      end
    end

    test "io_lib:write/2" do
      mfa = {:io_lib, :write, 2}

      assert fixed_call_signs(mfa, [:unknown, {:fixed, 10}]) == []
      assert fixed_call_signs(mfa, [:unknown, {:fixed, []}]) == [option: :pretty_print]
      assert fixed_call_signs(mfa, [:unknown, :unknown]) == [option: :pretty_print]
    end

    test "a function that isn't guarded" do
      assert fixed_call_signs({:io_lib, :write, 1}, [:unknown]) == []
      assert fixed_call_signs({:io_lib_format, :fwrite_g, 1}, [:unknown]) == []
      assert fixed_call_signs({:io_lib_format, :indentation, 2}, [:unknown, :unknown]) == []
      assert fixed_call_signs({MyFormatter, :format, 2}, [:unknown, :unknown]) == []
    end

    test "args that aren't known at all" do
      assert fixed_call_signs({:io, :format, 2}, :unknown) == [option: :pretty_print]
      assert fixed_call_signs({MyFormatter, :format, 2}, :unknown) == []
    end
  end

  describe "call_signs/4, forwarders" do
    test "a function that passes on args its caller was checked for" do
      for from <- [
            {:io_lib, :bformat, 2},
            {:io_lib, :bformat, 3},
            {:io_lib, :bfwrite, 2},
            {:io_lib, :bfwrite, 3},
            {:io_lib, :bwrite, 2},
            {:io_lib, :format, 2},
            {:io_lib, :format, 3},
            {:io_lib, :fwrite, 2},
            {:io_lib, :fwrite, 3},
            {:io_lib, :write, 2},
            {:io_lib_format, :build, 1},
            {:io_lib_format, :"-build/2-fun-0-", 1}
          ] do
        assert {from, fixed_call_signs({:io_lib, :write, 5}, :unknown, from)} == {from, []}
      end
    end

    test "a function made out of a forwarder's code" do
      for from <- [
            {:erl_features, :approved, 0},
            {:erl_features, :configurable, 0},
            {:erl_features, :"-approved/0-lc$^0/1-0-", 1},
            {:erl_features, :"-collect_features/1-lc$^0/1-0-", 1}
          ] do
        assert {from, fixed_call_signs({:erl_features, :info, 1}, [:unknown], from)} == {from, []}
      end
    end

    test "other functions of the same modules" do
      for from <- [
            {:erl_features, :approved, 1},
            {:erl_features, :"-approved/1-lc$^0/1-0-", 1},
            {:erl_features, :"-long/1-lc$^0/1-0-", 1}
          ] do
        assert {from, fixed_call_signs({:erl_features, :info, 1}, [:unknown], from)} ==
                 {from, [option: :unknown_feature]}
      end

      assert fixed_call_signs({:io_lib, :format, 2}, :unknown, {:io_lib, :do_format_prompt, 2}) ==
               [option: :pretty_print]
    end

    test "a forwarder of another rule" do
      from = {:io_lib, :format, 2}

      assert fixed_call_signs({:erl_features, :info, 1}, [:unknown], from) ==
               [option: :unknown_feature]
    end
  end

  describe "call_signs/4, calls by name that can't be of a guarded function" do
    test "in file:write/2" do
      args = [:unknown, :unknown]

      assert call_signs({:file, :write, 2}, :unknown, {:fixed, :write}, args) == []

      assert call_signs({:file, :write, 3}, :unknown, {:fixed, :write}, args) ==
               [option_by_name: :pretty_print]

      # A call with the module written out still counts.
      assert fixed_call_signs({:io_lib, :write, 2}, args, {:file, :write, 2}) ==
               [option: :pretty_print]
    end

    # The rule leaves out every call by name of the function, so a new OTP version must not add one.
    test "file:write/2 calls only the module of a file descriptor by name" do
      {:file, binary, _path} = :code.get_object_code(:file)

      assert %{body: body} =
               binary
               |> BeamFile.read()
               |> Map.fetch!(:functions)
               |> Enum.find(&match?(%{name: :write, arity: 2}, &1))

      # The module is the 2nd element of the record.
      assert [
               {:test, :is_tagged_tuple, _fail, [{:x, 0}, 3, {:atom, :file_descriptor}]},
               {:allocate, _stack_need, _live},
               {:get_tuple_element, {:x, 0}, 1, {:x, 2}},
               {:move, {:atom, :write}, {:x, 3}},
               {:line, _location},
               {:apply_last, 2, _deallocate} | other_instructions
             ] = Enum.drop_while(body, &(not match?({:test, :is_tagged_tuple, _fail, _args}, &1)))

      instructions_before = Enum.take_while(body, &(not match?({:apply_last, _arity, _n}, &1)))

      by_name_call? = fn instruction ->
        match?({:apply, _arity}, instruction) or
          match?({:apply_last, _arity, _deallocate}, instruction) or
          match?({_call, _arity, {:extfunc, :erlang, _function, _ext_arity}}, instruction) or
          match?({_call, _arity, {:extfunc, :erlang, _function, _ext_arity}, _n}, instruction)
      end

      refute Enum.any?(instructions_before ++ other_instructions, by_name_call?)
    end

    test "in the dispatch of a protocol" do
      from = {MyProtocol, :format, 2}
      args = [:unknown, :unknown]
      by_name = [option_by_name: :pretty_print]

      assert call_signs(from, :implementation, {:fixed, :format}, args) == []

      # Another name, another arity and another function of the protocol.
      assert call_signs(from, :implementation, {:fixed, :fwrite}, args) == by_name
      assert call_signs(from, :implementation, {:fixed, :format}, [:unknown]) == by_name
      assert call_signs(from, :implementation, {:fixed, :format}, :unknown) == by_name
      assert call_signs(@caller, :implementation, {:fixed, :format}, args) == by_name
      assert call_signs(from, :unknown, {:fixed, :format}, args) == by_name
    end
  end

  describe "call_signs/4, calls by name" do
    test "are checked with every guarded function of the name and arity" do
      name = {:fixed, :format}

      assert call_signs(@caller, :unknown, name, [{:fixed, "~s"}, :unknown]) == []

      assert call_signs(@caller, :unknown, name, [{:fixed, "~p"}, :unknown]) ==
               [option_by_name: :pretty_print]

      assert call_signs(@caller, :unknown, name, [:unknown, :unknown]) ==
               [option_by_name: :pretty_print]

      assert call_signs(@caller, :unknown, name, :unknown) == [option_by_name: :pretty_print]

      assert call_signs(@caller, :unknown, {:fixed, :info}, [:unknown]) ==
               [option_by_name: :unknown_feature]
    end

    test "with another arity or name" do
      assert call_signs(@caller, :unknown, {:fixed, :format}, List.duplicate(:unknown, 4)) == []
      assert call_signs(@caller, :unknown, {:fixed, :my_name}, [:unknown]) == []
    end

    test "with an unknown name" do
      assert call_signs(@caller, :unknown, :unknown, :unknown) == []
      assert call_signs(@caller, {:fixed, :io}, :unknown, :unknown) == []
    end
  end

  test "gated_call_rule/2" do
    print = {:io_lib_format, :print, 12}

    assert gated_call_rule(print, {:io_lib_pretty, :print, 2}) == :pretty_print
    assert gated_call_rule(print, {:io_lib, :write, 5}) == nil
    assert gated_call_rule(@caller, {:io_lib_pretty, :print, 2}) == nil
  end

  describe "gated_calls/0" do
    # A caller or callee that a new OTP or Elixir version renames is no longer gated.
    test "each one exists in the running OTP and Elixir version" do
      for {{module, function, arity} = from, to} <- gated_calls() do
        {^module, binary, _path} = :code.get_object_code(module)

        calls =
          binary
          |> BeamFile.read()
          |> Bytecode.list_calls()
          |> Map.fetch!({function, arity})

        assert {from, to in calls} == {from, true}
      end
    end
  end

  test "guarded_functions/1" do
    unknown_feature_mfas =
      :unknown_feature
      |> guarded_functions()
      |> Enum.sort()

    assert unknown_feature_mfas == [
             {:erl_features, :info, 1},
             {:erl_features, :keywords, 1},
             {:erl_features, :long, 1},
             {:erl_features, :short, 1}
           ]

    assert {:io_lib, :format, 2} in guarded_functions(:pretty_print)
  end

  describe "ir_names/1" do
    test "names of guarded functions at any depth" do
      code = """
      fn x, :format = name ->
        y = if x, do: :keywords, else: [a: {%{"b" => :info}, :my_name}]
        apply(x, name, y)
      end
      """

      ir = IR.for_code(code, %Context{})
      assert ir_names(ir) == MapSet.new([:format, :info, :keywords])
    end

    test "names of called functions aren't atoms of the code" do
      ir = IR.for_code("mod.format(x)", %Context{})
      assert ir_names(ir) == MapSet.new()
    end
  end

  describe "ir_signs/4" do
    test "remote call" do
      assert code_signs(~s|:io.format("~s", [x])|) == []
      assert code_signs(~s|:io.format("~p", [x])|) == [option: :pretty_print]
      assert code_signs(~s|:io.format([?~, ?s], [x])|) == []
      assert code_signs(~s|:io.format([?~, ?p], [x])|) == [option: :pretty_print]
      assert code_signs(~s|:io.format(:"~s", [x])|) == []
      assert code_signs(~s|:io.format(:"~p", [x])|) == [option: :pretty_print]
      assert code_signs(~s|:io_lib.write(x, 10)|) == []
      assert code_signs(~s|:erl_features.info(x)|) == [option: :unknown_feature]
    end

    test "remote call with an arg that isn't fixed" do
      assert code_signs(~s|:io.format(x, [y])|) == [option: :pretty_print]
      assert code_signs(~S|:io.format("~s#{x}", [y])|) == [option: :pretty_print]
      assert code_signs(~s|:io.format([?~, x], [y])|) == [option: :pretty_print]
      assert code_signs(~s|:io_lib.format("~s", [x], [])|) == [option: :pretty_print]
    end

    test "local call in the guarded function's own module" do
      ir = %IR.LocalFunctionCall{
        function: :format,
        args: [%IR.StringType{value: "~p"}, %IR.Variable{name: :x}]
      }

      assert ir_signs(ir, {:io_lib, :my_fun, 1}, []) == [option: :pretty_print]
      assert ir_signs(ir, @caller, []) == []

      light_ir = %{ir | args: [%IR.StringType{value: "~s"}, %IR.Variable{name: :x}]}
      assert ir_signs(light_ir, {:io_lib, :my_fun, 1}, []) == []
    end

    test "capture" do
      assert %IR.AnonymousFunctionType{clauses: [%{body: %IR.Block{expressions: [call]}}]} =
               IR.for_code("&:io.format/2", %Context{})

      assert ir_signs(call, @caller, []) == [option: :pretty_print]
    end

    test "written-out apply/3" do
      assert code_signs(~s|:erlang.apply(:io, :format, ["~s", x])|) == []
      assert code_signs(~s|:erlang.apply(:io, :format, ["~p", x])|) == [option: :pretty_print]
      assert code_signs(~s|:erlang.apply(:io, :format, args)|) == [option: :pretty_print]

      assert code_signs(~s|:erlang.apply(:io, :format, ["~s" \| args])|) == [
               option: :pretty_print
             ]
    end

    test "written-out spawn, hibernate and their wrappers" do
      for call <- [":erlang.spawn", ":erlang.hibernate", ":proc_lib.spawn", "Process.hibernate"] do
        assert {call, code_signs(~s|#{call}(:io, :format, ["~s", x])|)} == {call, []}

        assert {call, code_signs(~s|#{call}(:io, :format, ["~p", x])|)} ==
                 {call, [option: :pretty_print]}
      end

      assert code_signs(~s|:erlang.spawn(node, :io, :format, ["~p", x])|) ==
               [option: :pretty_print]

      assert code_signs(~s|:erlang.spawn_request(:io, :format, ["~p", x], [])|) ==
               [option: :pretty_print]

      for name <- ["apply_after", "apply_interval", "apply_repeatedly"] do
        assert {name, code_signs(~s|:timer.#{name}(10, :io, :format, ["~s", x])|)} == {name, []}

        assert {name, code_signs(~s|:timer.#{name}(10, :io, :format, ["~p", x])|)} ==
                 {name, [option: :pretty_print]}
      end
    end

    test "written-out Task.async/3 and other functions that run a named function" do
      for start <- ["Task.async(", ":timer.tc(", ":rpc.call(node, "] do
        assert {start, code_signs(~s|#{start}:io, :format, ["~s", x])|)} == {start, []}

        assert {start, code_signs(~s|#{start}:io, :format, ["~p", x])|)} ==
                 {start, [option: :pretty_print]}
      end
    end

    # Agent.get/4 puts the agent's state in front of the args list, so the format is the second arg.
    test "written-out call of a function that puts front args before the args list" do
      assert code_signs(~s|Agent.get(agent, :io, :format, ["~s", x])|) == []

      assert code_signs(~s|Agent.get(agent, :io, :format, ["~p", x])|) == [option: :pretty_print]
      assert code_signs(~s|Agent.get(agent, :io, :format, ["~s"])|) == [option: :pretty_print]
    end

    test "function named in a tuple" do
      heavy = [option: :pretty_print]

      assert code_signs(~s|Registry.dispatch(r, k, {:io, :format, ["~s", x]})|) == []
      assert code_signs(~s|Registry.dispatch(r, k, {:io, :format, ["~p", x]})|) == heavy
      assert code_signs(~s|:rpc.pmap({:io, :format}, ["~s", x], list)|) == []
      assert code_signs(~s|:rpc.pmap({:io, :format}, ["~p", x], list)|) == heavy

      light_tuple = ~s|{:io, :format, ["~s", x]}|
      heavy_tuple = ~s|{:io, :format, ["~p", x]}|

      assert code_signs(":rpc.parallel_eval([#{light_tuple}, #{light_tuple}])") == []
      assert code_signs(":rpc.parallel_eval([#{light_tuple}, #{heavy_tuple}])") == heavy
    end

    test "function named in a tuple the call doesn't show" do
      by_name = [option_by_name: :pretty_print]

      assert code_signs("Registry.dispatch(r, k, tuple)", [:format]) == by_name
      assert code_signs("Registry.dispatch(r, k, tuple)") == []
      assert code_signs(":rpc.pmap(tuple, args, list)", [:format]) == by_name
      assert code_signs(":rpc.parallel_eval([{:lists, :sort, [x]}, tuple])", [:format]) == by_name
    end

    test "call on a module that isn't written out" do
      assert code_signs(~s|mod.format("~s", x)|) == []
      assert code_signs(~s|mod.format("~p", x)|) == [option_by_name: :pretty_print]
      assert code_signs(~s|mod.format(x, y)|) == [option_by_name: :pretty_print]
      assert code_signs(~s|mod.format(x, y, z, v)|) == []
      assert code_signs(~s|mod.my_fun(x)|) == []
    end

    test "call of a protocol's function on the implementation" do
      by_name = [option_by_name: :pretty_print]

      signs = fn code, protocol? ->
        code
        |> IR.for_code(%Context{module: MyModule})
        |> ir_signs({MyModule, :format, 2}, [], protocol?)
      end

      assert signs.("impl_for!(x).format(x, y)", true) == []
      assert signs.("impl_for!(x).format(x, y)", false) == by_name
      assert signs.("impl_for!(x).fwrite(x, y)", true) == by_name
      assert signs.("impl_for(x).format(x, y)", true) == by_name
      assert signs.("mod.format(x, y)", true) == by_name
    end

    # Elixir's defprotocol makes this code, so a change of it there must fail here.
    test "call of a protocol's function on the implementation, compiled by Elixir" do
      [{module, binary}] =
        Code.compile_string("""
        defprotocol Hologram.Compiler.FixedOptionsTest.Protocol do
          def format(value, other)
        end
        """)

      %IR.ModuleDefinition{body: %IR.Block{expressions: definitions}} =
        IR.for_module(module, binary)

      assert [%IR.FunctionDefinition{clause: %{body: %IR.Block{expressions: [call]}}}] =
               Enum.filter(definitions, &match?(%{name: :format, arity: 2}, &1))

      assert %IR.RemoteFunctionCall{function: :format} = call
      assert ir_signs(call, {module, :format, 2}, [], true) == []
      assert ir_signs(call, {module, :format, 2}, [], false) == [option_by_name: :pretty_print]
    end

    test "apply/3 with a module that isn't written out" do
      assert code_signs(~s|:erlang.apply(mod, :format, ["~s", x])|) == []

      assert code_signs(~s|:erlang.apply(mod, :format, ["~p", x])|) ==
               [option_by_name: :pretty_print]

      assert code_signs(~s|:erlang.apply(mod, :format, args)|) == [option_by_name: :pretty_print]
      assert code_signs(~s|:erlang.apply(mod, fun, args)|) == []
    end

    test "function name that isn't written out in the call" do
      call = ~s|:erlang.apply(mod, name, ["~p", x])|

      assert code_signs(call, [:format]) == [option_by_name: :pretty_print]
      assert code_signs(call, [:format, :fwrite]) == [option_by_name: :pretty_print]
      assert code_signs(call, [:info]) == []

      assert code_signs(~s|:erlang.apply(mod, name, ["~s", x])|, [:format]) == []
      assert code_signs(~s|:erlang.apply(:io, name, args)|, [:format]) == [option: :pretty_print]

      assert code_signs(~s|Function.capture(mod, name, 2)|, [:format]) == [
               option_by_name: :pretty_print
             ]
    end

    test "fun made by name" do
      for call <- [":erlang.make_fun", "Function.capture"] do
        assert {call, code_signs("#{call}(:io, :format, 2)")} == {call, [option: :pretty_print]}

        assert {call, code_signs("#{call}(mod, :format, 2)")} ==
                 {call, [option_by_name: :pretty_print]}

        assert {call, code_signs("#{call}(mod, :format, arity)")} ==
                 {call, [option_by_name: :pretty_print]}

        assert {call, code_signs("#{call}(mod, :format, 4)")} == {call, []}
      end
    end

    test "module atom" do
      assert code_signs(":io") == [option_by_name: :pretty_print]
      assert code_signs(":erl_features") == [option_by_name: :unknown_feature]
      assert code_signs(":format") == []
    end

    test "other IR" do
      assert code_signs("x") == []
      assert code_signs(~s|"~p"|) == []
    end
  end

  describe "module_signs/2" do
    test "the modules of the rules" do
      for {module, rule} <- [
            {:erl_features, :unknown_feature},
            {:io, :pretty_print},
            {:io_lib, :pretty_print},
            {:io_lib_format, :pretty_print}
          ] do
        assert {module, module_signs(@caller, module)} == {module, [option_by_name: rule]}
      end
    end

    test "other atoms" do
      assert module_signs(@caller, :io_lib_pretty) == []
      assert module_signs(@caller, nil) == []
    end

    test "in a module of the same rule" do
      assert module_signs({:io_lib, :test_modules_loaded, 3}, :io_lib_format) == []
      assert module_signs({:io, :format, 2}, :io) == []
      assert module_signs({String, :my_fun, 1}, :io) == [option_by_name: :pretty_print]
    end
  end

  describe "named_call_signs/3" do
    test "known name" do
      named_call = {:unknown, {:fixed, :format}, :unknown}
      assert named_call_signs(@caller, named_call, [:info]) == [option_by_name: :pretty_print]
    end

    test "unknown name" do
      named_call = {:unknown, :unknown, [:unknown]}

      assert named_call_signs(@caller, named_call, [:format, :fwrite, :info]) ==
               [option_by_name: :pretty_print, option_by_name: :unknown_feature]

      assert named_call_signs(@caller, named_call, []) == []
    end
  end

  test "rules/0" do
    assert Enum.sort(rules()) == [:pretty_print, :unknown_feature]
  end

  test "source_function/2" do
    assert source_function(:my_fun, 2) == "my_fun/2"
    assert source_function(:"-my_fun/2-fun-0-", 1) == "my_fun/2"
    assert source_function(:"-my_fun/2-lc$^0/1-0-", 3) == "my_fun/2"
    assert source_function(:-, 2) == "-/2"
    assert source_function(:"-my-fun", 2) == "-my-fun/2"
  end

  describe "split_named/2" do
    test "the args list" do
      apply_mfa = {:erlang, :apply, 3}

      assert split_named(apply_mfa, [:m, :f, {:fixed, [1, 2]}]) ==
               [{:m, :f, [{:fixed, 1}, {:fixed, 2}]}]

      assert split_named(apply_mfa, [:m, :f, {:list, [:unknown]}]) == [{:m, :f, [:unknown]}]
      assert split_named(apply_mfa, [:m, :f, {:fixed, [1 | 2]}]) == [{:m, :f, :unknown}]
      assert split_named(apply_mfa, [:m, :f, {:fixed, 1}]) == [{:m, :f, :unknown}]
      assert split_named(apply_mfa, [:m, :f, :unknown]) == [{:m, :f, :unknown}]
    end

    test "each function that runs the function its args name" do
      args = [:m, :f, {:fixed, []}]

      for {module, function} <- [
            {:erlang, :apply},
            {:erlang, :hibernate},
            {:erlang, :spawn},
            {:proc_lib, :hibernate},
            {:proc_lib, :spawn},
            {Process, :hibernate},
            {Task, :async}
          ] do
        assert {module, function, split_named({module, function, 3}, args)} ==
                 {module, function, [{:m, :f, []}]}
      end
    end

    test "both forms of spawn_request/4" do
      mfa = {:erlang, :spawn_request, 4}

      assert split_named(mfa, [:n, :m, {:fixed, :f}, {:fixed, []}]) == [{:m, {:fixed, :f}, []}]
      assert split_named(mfa, [:m, {:fixed, :f}, {:fixed, []}, :o]) == [{:m, {:fixed, :f}, []}]
    end

    test "timer function, whose first arg is the time" do
      for function <- [:apply_after, :apply_interval, :apply_repeatedly] do
        assert {function, split_named({:timer, function, 4}, [:t, :m, :f, {:fixed, []}])} ==
                 {function, [{:m, :f, []}]}
      end
    end

    test "a function that makes a fun" do
      mfa = {:erlang, :make_fun, 3}

      assert split_named(mfa, [:m, :f, {:fixed, 2}]) == [{:m, :f, [:unknown, :unknown]}]
      assert split_named(mfa, [:m, :f, {:fixed, 256}]) == [{:m, :f, :unknown}]
      assert split_named(mfa, [:m, :f, :unknown]) == [{:m, :f, :unknown}]
    end

    test "a function that puts front args before the args list" do
      mfa = {Agent, :get, 4}

      assert split_named(mfa, [:a, :m, :f, {:fixed, [1]}]) == [{:m, :f, [:unknown, {:fixed, 1}]}]
      assert split_named(mfa, [:a, :m, :f, :unknown]) == [{:m, :f, :unknown}]
    end

    test "a function that takes a tuple" do
      mfa = {Registry, :dispatch, 3}
      named_calls = [{{:fixed, :m}, {:fixed, :f}, [:unknown, {:fixed, 1}]}]

      assert split_named(mfa, [:r, :k, {:fixed, {:m, :f, [1]}}]) == named_calls

      assert split_named(mfa, [:r, :k, {:tuple, [{:fixed, :m}, {:fixed, :f}, {:fixed, [1]}]}]) ==
               named_calls

      assert split_named(mfa, [:r, :k, :unknown]) == [{:unknown, :unknown, :unknown}]

      assert split_named({:rpc, :pmap, 3}, [{:tuple, [:m, :f]}, {:fixed, [1]}, :l]) ==
               [{:m, :f, [:unknown, {:fixed, 1}]}]
    end

    test "a function that takes a list of tuples" do
      mfa = {:rpc, :parallel_eval, 1}
      tuple_1 = {:tuple, [:m1, :f1, {:fixed, []}]}
      tuple_2 = {:tuple, [:m2, :f2, :unknown]}
      unknown_call = {:unknown, :unknown, :unknown}

      assert split_named(mfa, [{:list, [tuple_1, tuple_2]}]) ==
               [{:m1, :f1, []}, {:m2, :f2, :unknown}]

      assert split_named(mfa, [{:list, [tuple_1, :unknown]}]) == [unknown_call, {:m1, :f1, []}]
      assert split_named(mfa, [:unknown]) == [unknown_call]
    end

    test "a function that runs the function its args name" do
      mfa = {Task, :start, 3}
      m = {:fixed, :m}
      f = {:fixed, :f}

      assert split_named(mfa, [{:fixed, :timer}, {:fixed, :tc}, {:list, [m, f, {:list, [:x]}]}]) ==
               [
                 {{:fixed, :timer}, {:fixed, :tc}, [m, f, {:list, [:x]}]},
                 {m, f, [:x]}
               ]

      assert split_named(mfa, [{:fixed, :erlang}, {:fixed, :apply}, {:fixed, [:m, :f, [1]]}]) ==
               [
                 {{:fixed, :erlang}, {:fixed, :apply}, [m, f, {:fixed, [1]}]},
                 {m, f, [{:fixed, 1}]}
               ]
    end

    test "a function that runs the function its args name, with args that aren't known" do
      mfa = {Task, :start, 3}
      unknown_call = {:unknown, :unknown, :unknown}

      for {module, function} <- [
            {:timer, :tc},
            {:erlang, :apply},
            {:erlang, :make_fun},
            {Function, :capture}
          ] do
        call = {{:fixed, module}, {:fixed, function}, :unknown}
        args = [{:fixed, module}, {:fixed, function}, :unknown]

        assert split_named(mfa, args) == [call, unknown_call]
      end

      assert split_named(mfa, [{:fixed, :m}, {:fixed, :f}, :unknown]) ==
               [{{:fixed, :m}, {:fixed, :f}, :unknown}]
    end

    test "any other function" do
      assert split_named({:erlang, :error, 3}, [:m, :f, {:fixed, []}]) == nil
      assert split_named({MyModule, :apply, 3}, [:m, :f, {:fixed, []}]) == nil
    end
  end
end
