-module(fixture_prop).

-compile(export_all).

-include_lib("common_test/include/ct_property_test.hrl").

holds() -> ?FORALL(List, list(integer()), lists:reverse(lists:reverse(List)) =:= List).

doesnt_hold() -> ?FORALL(Number, integer(), is_atom(Number)).

draws_atoms() -> ?FORALL(Atom, ct_proper_ext:existing_atom(), is_atom(Atom)).

draws_numbers() ->
    ?FORALL(Number, choose(1, 1000000), begin put(numbers, [Number | get(numbers)]), true end).
