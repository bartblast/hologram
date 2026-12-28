defmodule Hologram.Compiler.Bytecode.ModuleInfoCallsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.ModuleInfoCalls

  require Hologram.NativeRecord

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.NativeRecord

  describe "list/1" do
    test "erlang:get_module_info/1,2 with each external call instruction" do
      for arity <- [1, 2] do
        mfa = {:extfunc, :erlang, :get_module_info, arity}

        for call <- [
              {:call_ext, arity, mfa},
              {:call_ext_last, arity, mfa, 0},
              {:call_ext_only, arity, mfa}
            ] do
          assert list_in_body([{:move, {:atom, :m}, {:x, 0}}, call]) == [
                   {:m, :module_info, arity - 1}
                 ]
        end
      end
    end

    test "erlang:get_module_info/2 with an unknown item" do
      assert list_in_body([
               {:move, {:x, 0}, {:x, 1}},
               {:move, {:atom, :m}, {:x, 0}},
               {:call_ext_only, 2, {:extfunc, :erlang, :get_module_info, 2}}
             ]) == [{:m, :module_info, 1}]
    end

    test "erlang:get_module_info/1,2 with a module that isn't known or isn't an atom" do
      for arity <- [1, 2] do
        call = {:call_ext, arity, {:extfunc, :erlang, :get_module_info, arity}}

        assert list_in_body([call]) == []
        assert list_in_body([{:move, {:literal, [:m]}, {:x, 0}}, call]) == []
        assert list_in_body([{:move, {:atom, :m}, {:x, 0}}, {:label, 5}, call]) == []
      end
    end

    test "__info__/1 with each external call instruction" do
      mfa = {:extfunc, MyModule, :__info__, 1}

      for call <- [{:call_ext, 1, mfa}, {:call_ext_last, 1, mfa, 0}, {:call_ext_only, 1, mfa}] do
        assert list_in_body([{:move, {:atom, :md5}, {:x, 0}}, call]) == [
                 {MyModule, :module_info, 1}
               ]
      end
    end

    test "__info__/1 with a key it reads from the module's info" do
      for key <- [:attributes, :compile, :md5] do
        assert list_for_info_key({:atom, key}) == [{MyModule, :module_info, 1}]
      end
    end

    test "__info__/1 with a key it answers itself" do
      for key <- [:deprecated, :exports_md5, :functions, :macros, :module, :struct] do
        assert list_for_info_key({:atom, key}) == []
      end
    end

    test "__info__/1 with a value that is no key" do
      assert list_for_info_key({:atom, :other}) == []
      assert list_for_info_key({:literal, [:md5]}) == []
    end

    test "__info__/1 with an unknown key" do
      call = {:call_ext_only, 1, {:extfunc, MyModule, :__info__, 1}}

      assert list_for_info_key({:y, 0}) == [{MyModule, :module_info, 1}]
      assert list_in_body([call]) == [{MyModule, :module_info, 1}]

      # Other code can jump to the label with another key.
      assert list_in_body([{:move, {:atom, :functions}, {:x, 0}}, {:label, 5}, call]) == [
               {MyModule, :module_info, 1}
             ]
    end

    test "a fun of __info__/1, also inside a literal" do
      fun = Function.capture(MyModule, :__info__, 1)

      for term <- [fun, [1, fun], [1 | fun], {:ok, fun}, %{a: fun}, %{fun => 1}] do
        assert list_in_body([{:move, {:literal, term}, {:x, 0}}, :return]) == [
                 {MyModule, :module_info, 1}
               ]
      end

      assert list_in_body([
               {:put_tuple2, {:x, 0}, {:list, [{:x, 0}, {:literal, fun}]}},
               :return
             ]) == [{MyModule, :module_info, 1}]
    end

    if NativeRecord.supported?() do
      test "a fun of __info__/1 inside a native record" do
        record =
          NativeRecord.from_parts(:m, :point, true, x: Function.capture(MyModule, :__info__, 1))

        assert list_in_body([{:move, {:literal, record}, {:x, 0}}, :return]) == [
                 {MyModule, :module_info, 1}
               ]
      end
    end

    test "a fun of another function" do
      for fun <- [
            Function.capture(MyModule, :__info__, 2),
            Function.capture(MyModule, :f, 1),
            &:erlang.get_module_info/1
          ] do
        assert list_in_body([{:move, {:literal, fun}, {:x, 0}}, :return]) == []
      end
    end

    test "a fun of __info__/1 next to a call with a key it answers itself" do
      assert list_in_body([
               {:move, {:atom, :functions}, {:x, 0}},
               {:call_ext, 1, {:extfunc, MyModule, :__info__, 1}},
               {:move, {:literal, Function.capture(MyModule, :__info__, 1)}, {:x, 0}},
               :return
             ]) == [{MyModule, :module_info, 1}]
    end

    test "__info__/1 named in a call of a function that runs it" do
      assert list_in_body([
               {:move, {:atom, :__info__}, {:x, 1}},
               {:move, {:literal, [:md5]}, {:x, 2}},
               {:move, {:atom, MyModule}, {:x, 0}},
               {:call_ext_only, 3, {:extfunc, Task, :async, 3}}
             ]) == [{MyModule, :module_info, 1}]
    end

    test "a module asked for twice" do
      call = {:call_ext, 1, {:extfunc, MyModule, :__info__, 1}}
      assert list_in_body([call, call]) == [{MyModule, :module_info, 1}]
    end

    test "each call of a function" do
      assert list_in_body([
               {:move, {:atom, :md5}, {:x, 0}},
               {:call_ext, 1, {:extfunc, Module1, :__info__, 1}},
               {:move, {:atom, :m}, {:x, 0}},
               {:call_ext, 1, {:extfunc, :erlang, :get_module_info, 1}},
               {:move, {:atom, :functions}, {:x, 0}},
               {:call_ext, 1, {:extfunc, Module2, :__info__, 1}}
             ]) == [{Module1, :module_info, 1}, {:m, :module_info, 0}]
    end

    test "other calls" do
      for {module, function, arity} <- [
            {:erlang, :get_module_info, 3},
            {:erlang, :md5, 1},
            {:my_module, :get_module_info, 1},
            {MyModule, :__info__, 0},
            {MyModule, :__info__, 2}
          ] do
        assert list_in_body([
                 {:move, {:atom, :md5}, {:x, 0}},
                 {:call_ext, arity, {:extfunc, module, function, arity}}
               ]) == []
      end
    end

    test "the bodies of __info__/1 and module_info/0,1" do
      body = [
        {:move, {:atom, :m}, {:x, 0}},
        {:call_ext_only, 2, {:extfunc, :erlang, :get_module_info, 2}}
      ]

      for {name, arity} <- [__info__: 1, module_info: 0, module_info: 1] do
        assert list(function(name, arity, body)) == []
      end

      for {name, arity} <- [__info__: 2, module_info: 2] do
        assert list(function(name, arity, body)) == [{:m, :module_info, 1}]
      end
    end

    defp function(name, arity, body),
      do: %{name: name, arity: arity, entry: 2, fail: 1, location: nil, body: body}

    defp list_for_info_key(operand) do
      list_in_body([
        {:move, operand, {:x, 0}},
        {:call_ext_only, 1, {:extfunc, MyModule, :__info__, 1}}
      ])
    end

    defp list_in_body(body), do: list(function(:f, 0, body))
  end

  describe "list_term_calls/1" do
    test "the import of a regex's exported pattern" do
      assert list_term_calls([%{a: ~r/ab/E}]) == [{:re, :import, 1}]
      assert list_term_calls(:re_exported_pattern) == []
    end

    test "gives each function once, nested ones too" do
      term = [&Enum.count/1, {:a, %{b: &Enum.sum/1}}, (&Enum.count/1) | &Enum.max/1]

      assert list_term_calls(term) == [{Enum, :max, 1}, {Enum, :count, 1}, {Enum, :sum, 1}]
    end

    test "gives module_info/1 along with a fun of __info__/1" do
      assert list_term_calls(&Enum.__info__/1) == [
               {Enum, :__info__, 1},
               {Enum, :module_info, 1}
             ]
    end

    test "gives nothing for a term without funs" do
      assert list_term_calls([:a, {Enum, :count, 1}, "b", 1]) == []
    end
  end

  test "module_info_call?/1" do
    assert module_info_call?({:erlang, :get_module_info, 1})
    assert module_info_call?({:erlang, :get_module_info, 2})
    assert module_info_call?({MyModule, :__info__, 1})

    refute module_info_call?({:erlang, :get_module_info, 3})
    refute module_info_call?({:m, :get_module_info, 1})
    refute module_info_call?({MyModule, :__info__, 2})
    refute module_info_call?({:local, {:__info__, 1}})
    refute module_info_call?(:callback)
  end

  # These are on many pages, and none of them may bring a module's info along.
  test "Elixir's Inspect implementations ask for no module's info" do
    for module <- [Inspect.Duration, Inspect.Macro.Env, Inspect.URI, Inspect.Version],
        Code.ensure_loaded?(module) do
      {^module, binary, _path} = :code.get_object_code(module)

      calls =
        binary
        |> BeamFile.read()
        |> Bytecode.list_calls()

      for {_function, function_calls} <- calls, call <- function_calls do
        refute match?({_module, :module_info, _arity}, call)
      end
    end
  end
end
