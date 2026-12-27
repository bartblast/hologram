-module(compiled_fixture).

-export([
    add_awaited/2,
    apply_map/3,
    apply_twice/2,
    awaited_adder/1,
    map_each/2,
    map_through_lambda/2,
    multiplier/1,
    run/1,
    run_timed/2,
    shift_guard_clause/1
]).

-record(order, {items, total = 0}).

add_awaited(A, B) ->
    'Elixir.HologramFeatureTests.JavaScriptInterop.AsyncPage':awaited_sum(A, B).

apply_map(Name, Fun, List) ->
    {applied, erlang:apply(compiled_fixture, Name, [Fun, List])}.

apply_twice(Fun, X) ->
    Fun(Fun(X)).

awaited_adder(A) ->
    fun(B) -> add_awaited(A, B) end.

map_each(Fun, List) ->
    map_each(Fun, List, []).

map_each(_Fun, [], Acc) ->
    lists:reverse(Acc);
map_each(Fun, [Item | Rest], Acc) ->
    map_each(Fun, Rest, [Fun(Item) | Acc]).

map_through_lambda(Fun, List) ->
    lists:map(fun(Item) -> {Item, Fun(Item)} end, List).

multiplier(Factor) ->
    fun(Item) -> Item * Factor end.

run(Items) ->
    Factor = length(Items),
    Multiply = fun(Item) -> Item * Factor end,
    Order = add_items(Items, Multiply, #order{items = []}),
    {Order#order.total, lists:reverse(Order#order.items)}.

run_timed(A, B) ->
    {_Time, Result} =
        timer:tc('Elixir.HologramFeatureTests.NamedCallsFixture', timed_from_erlang, [A, B]),
    Result.

shift_guard_clause(Shift) when 1 bsl Shift > 0 ->
    guard_held;
shift_guard_clause(_Shift) ->
    fallback.

add_items([], _Transform, Order) ->
    Order;
add_items([Item | Rest], Transform, #order{items = Items, total = Total} = Order) ->
    NewItem = Transform(Item),
    add_items(Rest, Transform, Order#order{items = [NewItem | Items], total = Total + NewItem}).
