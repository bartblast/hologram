-module(internal_state_SUITE).

-compile(export_all).

all() -> [gets_reductions, sets_items, gets_other_item, sets_other_item].

gets_reductions(_Config) -> 4000 = erts_debug:get_internal_state(reds_left).

sets_items(_Config) ->
    true = erts_debug:set_internal_state(available_internal_state, true),
    true = erts_debug:set_internal_state(reds_left, 1).

gets_other_item(_Config) -> erts_debug:get_internal_state({binary_info, <<1>>}).

sets_other_item(_Config) -> erts_debug:set_internal_state(my_item, 1).
