-module(compiled_fixture).

-export([multiplier/1, run/1]).

-record(order, {items, total = 0}).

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
