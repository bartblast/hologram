-module(scopes_SUITE).

-compile(export_all).

all() ->
    [{group, hangs}, top, {group, outer}, {group, twice}, {group, skips}, {group, raises},
     {group, returns_failure}, {group, returns_no_config}, {group, end_raises},
     {group, end_returns_failure}, {group, left_out}, {group, twice}].

groups() ->
    [{end_raises, [], [in_end_raises]},
     {end_returns_failure, [], [in_end_returns_failure]},
     {hangs, [], [{hangs_inner, [], [loops, after_loop]}]},
     {left_out, [], [not_run]},
     {outer, [], [in_outer, {inner, [], [in_inner]}, after_inner]},
     {raises, [], [in_raises, {raises_inner, [], [in_raises_inner]}]},
     {returns_failure, [], [in_returns_failure]},
     {returns_no_config, [], [in_returns_no_config]},
     {skips, [], [in_skips, {skips_inner, [], [in_skips_inner]}]},
     {twice, [], [in_twice]}].

init_per_suite([{data_dir, _}, {priv_dir, _}]) ->
    log(init_suite),
    put(my_key, 1),
    [{path, []}].

%% No case runs after it, so it returns the calls made since the browser started.
end_per_suite(Config) -> {fail, {saw, lists:reverse(persistent_term:get(?MODULE)), Config}}.

init_per_group(Name, Config) ->
    log({init, Name}),
    %% Nothing is left in the process dictionary by the calls before.
    undefined = put(my_key, 1),
    init_group(Name, Config).

init_group(raises, _Config) -> error(badarg);
init_group(returns_failure, _Config) -> {fail, my_reason};
init_group(returns_no_config, _Config) -> ok;
init_group(skips, _Config) -> {skip, "group"};
init_group(Name, [{path, Path}]) -> [{path, [Name | Path]}].

end_per_group(Name, [{path, Path}]) ->
    log({'end', Name, Path}),
    undefined = put(my_key, 1),
    end_group(Name).

end_group(end_raises) -> error(badarg);
end_group(end_returns_failure) -> {fail, my_reason};
end_group(_Name) -> {skip, "ignored"}.

after_inner([{path, [outer]}]) -> log(after_inner).

after_loop([{path, [hangs_inner, hangs]}]) -> log(after_loop).

in_end_raises([{path, [end_raises]}]) -> log(in_end_raises).

in_end_returns_failure([{path, [end_returns_failure]}]) -> log(in_end_returns_failure).

in_inner([{path, [inner, outer]}]) -> log(in_inner).

in_outer([{path, [outer]}]) -> log(in_outer).

in_raises(_Config) -> log(in_raises).

in_raises_inner(_Config) -> log(in_raises_inner).

in_returns_failure(_Config) -> log(in_returns_failure).

in_returns_no_config(_Config) -> log(in_returns_no_config).

in_skips(_Config) -> log(in_skips).

in_skips_inner(_Config) -> log(in_skips_inner).

in_twice([{path, [twice]}]) -> log(in_twice).

loops(Config) -> loops(Config).

not_run(_Config) -> log(not_run).

top([{path, []}]) -> log(top).

log(Event) -> persistent_term:put(?MODULE, [Event | persistent_term:get(?MODULE, [])]).
