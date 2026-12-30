-module(runner_SUITE).

-compile(export_all).

all() ->
    [passes, logs, sets_timetrap, gets_timetrap_info, gets_config_default, has_fixed_timezone,
     fails_match, misses_function, returns_failure, returns_skip, saves_skip, throws_skip, loops,
     never_settles, passes_after_hangs, not_run, {group, again}].

groups() -> [{again, [], [passes, not_run]}].

passes(_Config) -> any_value.

logs(_Config) -> ok = ct:log("text", []).

sets_timetrap(_Config) -> infinity = ct:timetrap({seconds, 1}).

gets_timetrap_info(_Config) -> {infinity, {false, 1}} = ct:get_timetrap_info().

gets_config_default(_Config) -> 8 = ct:get_config({?MODULE, my_key}, 8).

has_fixed_timezone(_Config) ->
    {{2000, 1, 1}, {13, 0, 0}} = erlang:universaltime_to_localtime({{2000, 1, 1}, {12, 0, 0}}),
    {{2000, 7, 1}, {14, 0, 0}} = erlang:universaltime_to_localtime({{2000, 7, 1}, {12, 0, 0}}).

fails_match(_Config) -> expected = passes([]).

misses_function(_Config) -> missing_module:missing_function(1).

returns_failure(_Config) -> {failed, returned}.

returns_skip(_Config) -> {skip, "returned"}.

saves_skip(_Config) -> {skip_and_save, "saved", [{my_key, 1}]}.

throws_skip(_Config) -> throw({skipped, "thrown"}).

loops(Config) -> loops(Config).

never_settles(_Config) ->
    'Elixir.Task':await('Elixir.Hologram.JS':eval(<<"new Promise(() => {})">>)).

passes_after_hangs(_Config) -> ok.

not_run(Config) -> loops(Config).
