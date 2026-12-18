-module(compiled_fixture_caller).

-export([map_each_tagged/2]).

map_each_tagged(Fun, List) ->
    {mapped, compiled_fixture:map_each(Fun, List)}.
