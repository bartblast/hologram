-module(compiled_fixture).

-export([add_awaited/2, map_each/2, map_through_lambda/2, multiplier/1, run/1]).

-record(order, {items, total = 0}).

add_awaited(A, B) ->
    'Elixir.HologramFeatureTests.JavaScriptInterop.AsyncPage':awaited_sum(A, B).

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

add_items([], _Transform, Order) ->
    Order;
add_items([Item | Rest], Transform, #order{items = Items, total = Total} = Order) ->
    NewItem = Transform(Item),
    add_items(Rest, Transform, Order#order{items = [NewItem | Items], total = Total + NewItem}).
