-module(atom_table_SUITE).

-compile(export_all).

all() -> [counts_atoms, doesnt_decode_index].

counts_atoms(_Config) ->
    Count = erlang:system_info(atom_count),
    %% The compiler would turn a literal name into an atom that exists from the start.
    _ = list_to_atom(integer_to_list(erlang:unique_integer())),
    true = erlang:system_info(atom_count) > Count,
    ok.

doesnt_decode_index(_Config) ->
    {'EXIT', {badarg, _}} = catch binary_to_term(<<131, 75, 0:24>>),
    ok.
