defmodule Hologram.Compiler.Bytecode.LogTargetsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.LogTargets

  @add_handler {:logger, :add_handler, 3}

  defp function(name, arity, operands) do
    body = Enum.map(operands, &{:move, &1, {:x, 0}})
    %{name: name, arity: arity, entry: 2, body: body}
  end

  describe "list/2" do
    test "function that adds handlers" do
      functions = [function(:run, 0, [{:atom, :my_id}, {:literal, %{level: MyModule}}])]

      for setter <- [
            {:logger, :add_handler, 3},
            {:logger, :add_handlers, 1},
            {:logger_server, :add_handler, 3}
          ] do
        calls = %{{:run, 0} => MapSet.new([{:erlang, :node, 0}, setter])}

        assert {setter, list(functions, calls)} ==
                 {setter,
                  %{
                    {:run, 0} => [
                      log_handler: MyModule,
                      log_handler: :level,
                      log_handler: :my_id
                    ]
                  }}
      end
    end

    test "function with the formatter key" do
      functions = [function(:run, 0, [{:literal, %{formatter: {MyModule, %{}}}}])]

      assert list(functions, %{{:run, 0} => MapSet.new()}) == %{
               {:run, 0} => [log_formatter: MyModule]
             }
    end

    test "function that adds a handler with a formatter" do
      functions = [
        function(:run, 0, [{:atom, MyHandler}, {:literal, %{formatter: {MyFormatter, %{}}}}])
      ]

      assert list(functions, %{{:run, 0} => MapSet.new([@add_handler])}) == %{
               {:run, 0} => [
                 log_handler: MyFormatter,
                 log_handler: MyHandler,
                 log_handler: :formatter,
                 log_formatter: MyFormatter,
                 log_formatter: MyHandler
               ]
             }
    end

    test "functions erlc made out of one function" do
      functions = [
        function(:run, 0, [{:literal, [my_id: MyHandler]}]),
        function(:"-run/0-lc$^0/1-0-", 1, [{:atom, :formatter}]),
        function(:"-run/0-fun-0-", 1, [{:atom, MyFormatter}]),
        function(:"-run/1-fun-0-", 1, [{:atom, MyOtherModule}]),
        function(:other, 0, [{:atom, MyOtherModule}])
      ]

      calls =
        functions
        |> Map.new(&{{&1.name, &1.arity}, MapSet.new()})
        |> Map.put({:"-run/0-fun-0-", 1}, MapSet.new([@add_handler]))

      assert list(functions, calls) == %{
               {:"-run/0-fun-0-", 1} => [
                 log_handler: MyFormatter,
                 log_handler: MyHandler,
                 log_handler: :formatter,
                 log_handler: :my_id
               ],
               {:"-run/0-lc$^0/1-0-", 1} => [
                 log_formatter: MyFormatter,
                 log_formatter: MyHandler,
                 log_formatter: :my_id
               ]
             }
    end

    test "other functions" do
      functions = [
        function(:run, 0, [{:atom, :my_id}]),
        function(:no_calls, 0, [{:atom, :formatter}, {:atom, :my_id}]),
        function(:unsupported, 0, [{:atom, :formatter}, {:atom, :my_id}])
      ]

      calls = %{
        {:run, 0} => MapSet.new([{:logger, :add_handler, 2}, {:logger, :set_handler_config, 3}]),
        {:unsupported, 0} => :unsupported
      }

      assert list(functions, calls) == %{}
    end
  end
end
