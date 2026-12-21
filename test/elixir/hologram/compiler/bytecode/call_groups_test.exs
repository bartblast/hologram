defmodule Hologram.Compiler.Bytecode.CallGroupsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.CallGroups

  defp call(name), do: {:call, 1, {:m, name, 1}}

  defp call_last(name), do: {:call_last, 1, {:m, name, 1}, 0}

  defp call_only(name), do: {:call_only, 1, {:m, name, 1}}

  # A function of module :m with arity 1.
  defp function(name, body) do
    %{name: name, arity: 1, entry: 2, fail: 1, location: nil, body: body}
  end

  describe "list/2" do
    test "functions that tail-call each other, in BEAM order" do
      for tail_call <- [&call_last/1, &call_only/1] do
        functions = [function(:b, [tail_call.(:a)]), function(:a, [tail_call.(:b)])]

        assert list(functions, :m) == [[b: 1, a: 1]]
      end
    end

    test "functions that call each other in non-tail calls" do
      functions = [function(:a, [call(:b), :return]), function(:b, [call(:a), :return])]

      assert list(functions, :m) == [[a: 1, b: 1]]
    end

    test "functions with the same name and different arities" do
      functions = [
        %{function(:a, [{:call_only, 2, {:m, :a, 2}}]) | arity: 1},
        %{function(:a, [{:call_only, 1, {:m, :a, 1}}]) | arity: 2}
      ]

      assert list(functions, :m) == [[a: 1, a: 2]]
    end

    test "a function that only calls itself" do
      functions = [function(:a, [call(:a), call_only(:a)])]

      assert list(functions, :m) == []
    end

    test "a chain of calls without a cycle" do
      functions = [
        function(:a, [call_only(:b)]),
        function(:b, [call_only(:c)]),
        function(:c, [:return])
      ]

      assert list(functions, :m) == []
    end

    test "many groups, ordered by first member" do
      functions = [
        function(:a, [call_only(:d)]),
        function(:b, [call_only(:c)]),
        function(:c, [call_only(:b)]),
        function(:d, [call(:b), call_only(:e)]),
        function(:e, [call_only(:a)])
      ]

      assert list(functions, :m) == [[a: 1, d: 1, e: 1], [b: 1, c: 1]]
    end

    test "a cycle through a function that isn't given" do
      functions = [function(:a, [call_only(:b)]), function(:b, [call_only(:c)])]

      assert list(functions, :m) == []
    end

    test "functions that call each other, in a bigger cycle through a function that isn't given" do
      functions = [
        function(:a, [call_only(:b)]),
        function(:b, [call(:a), call_only(:c)])
      ]

      assert list(functions, :m) == [[a: 1, b: 1]]
    end

    test "a remote call to the own module" do
      functions = [
        function(:a, [{:call_ext_only, 1, {:extfunc, :m, :b, 1}}]),
        function(:b, [call_only(:a)])
      ]

      assert list(functions, :m) == []
    end

    test "size limit" do
      body_a = [call_only(:b) | List.duplicate(:return, 249)]
      body_b = [call_only(:a) | List.duplicate(:return, 249)]

      assert list([function(:a, body_a), function(:b, body_b)], :m) == [[a: 1, b: 1]]
      assert list([function(:a, body_a), function(:b, [:return | body_b])], :m) == []
    end
  end
end
