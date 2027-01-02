-module(property_SUITE).

-compile(export_all).

all() ->
    [gets_tool, passes, fails, draws_atoms, draws_numbers, draws_other_numbers, decodes_other_terms].

init_per_suite(Config) -> ct_property_test:init_per_suite(Config).

end_per_suite(_Config) -> ok.

gets_tool([{property_test_tool, proper}, {data_dir, "/data/"}, {priv_dir, _}]) -> ok.

passes(Config) -> ct_property_test:quickcheck(fixture_prop:holds(), Config).

fails(Config) -> ct_property_test:quickcheck(fixture_prop:doesnt_hold(), Config).

draws_atoms(Config) -> ct_property_test:quickcheck(fixture_prop:draws_atoms(), Config).

%% Two cases that fail with the numbers two checks draw, so that the test can compare them.
draws_numbers(_Config) -> {fail, {drawn_numbers(), drawn_numbers()}}.

draws_other_numbers(_Config) -> {fail, {drawn_numbers(), drawn_numbers()}}.

%% Only an index of an atom is answered from the fixed list.
decodes_other_terms(_Config) ->
    my_atom = binary_to_term(term_to_binary(my_atom)),
    {'EXIT', {badarg, _}} = catch binary_to_term(<<131, 75, 16#FFFFFF:24>>),
    true = is_integer(erlang:system_info(process_count)),
    ok.

drawn_numbers() ->
    put(numbers, []),
    true = proper:quickcheck(fixture_prop:draws_numbers(), [quiet, {numtests, 5}]),
    get(numbers).
