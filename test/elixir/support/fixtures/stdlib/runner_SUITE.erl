-module(runner_SUITE).

-compile(export_all).

all() ->
    [passes, logs, sets_timetrap, gets_timetrap_info, gets_config_default, gets_dirs,
     writes_to_priv_dir, compiles_module_on_page, doesnt_compile_other_module, has_fixed_timezone, fails_match,
     misses_function, returns_failure, returns_skip, saves_skip, throws_skip, loops, never_settles,
     passes_after_hangs, not_run, {group, again}].

groups() -> [{again, [], [passes, not_run]}].

passes(_Config) -> any_value.

logs(_Config) -> ok = ct:log("text", []).

sets_timetrap(_Config) -> infinity = ct:timetrap({seconds, 1}).

gets_timetrap_info(_Config) -> {infinity, {false, 1}} = ct:get_timetrap_info().

gets_config_default(_Config) -> 8 = ct:get_config({?MODULE, my_key}, 8).

gets_dirs(Config) ->
    [{data_dir, "/data/"}, {priv_dir, "/$hologram/files/priv_dir/"}] = Config.

writes_to_priv_dir(Config) ->
    Dir = proplists:get_value(priv_dir, Config),
    {ok, []} = file:list_dir(Dir),
    ok = file:write_file(Dir ++ "my_file", "abc"),
    {ok, <<"abc">>} = file:read_file(Dir ++ "my_file").

compiles_module_on_page(Config) ->
    Path = filename:join(proplists:get_value(data_dir, Config), ?MODULE_STRING),
    {ok, ?MODULE} = compile:file(Path ++ ".erl"),
    {ok, ?MODULE} = compile:file(Path).

doesnt_compile_other_module(Config) ->
    error = compile:file(filename:join(proplists:get_value(data_dir, Config), "missing.erl")).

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
