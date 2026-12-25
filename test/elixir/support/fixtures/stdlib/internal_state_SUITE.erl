-module(internal_state_SUITE).

-compile(export_all).

all() -> [gets_other_state, gets_switch, sets_state].

gets_other_state(_Config) ->
    {'EXIT', {badarg, _}} = catch erts_debug:get_internal_state({internal_hash, a}),
    ok.

gets_switch(_Config) ->
    true = erts_debug:get_internal_state(available_internal_state),
    ok.

sets_state(_Config) ->
    true = erts_debug:set_internal_state(available_internal_state, true),
    true = erts_debug:set_internal_state(reds_left, 3),
    ok.
