-module(pausable_SUITE).

-compile(export_all).

%% A case whose name starts with "leaves" leaves what the case after it doesn't find.
all() ->
    [recurses_deep, shares_dictionary, waits_for_message, waits_with_timeout, takes_own_message,
     leaves_process, finds_no_process, leaves_message, finds_no_message, leaves_name, finds_no_name,
     calls_replaced_functions, scales_no_timetraps].

init_per_testcase(Case, Config) ->
    undefined = put(case_name, Case),
    [{init_pid, self()} | Config].

end_per_testcase(Case, _Config) ->
    Case = get(case_name),
    ok.

recurses_deep(_Config) ->
    100000 = length(copy(lists:seq(1, 100000), fun(Item) -> Item end)).

%% Not a tail call. The fun call makes the function pausable.
copy([], _Fun) -> [];
copy([Item | Rest], Fun) -> [Fun(Item) | copy(Rest, Fun)].

shares_dictionary(Config) ->
    shares_dictionary = get(case_name),
    true = proplists:get_value(init_pid, Config) =:= self().

waits_for_message(_Config) -> receive_message().

waits_with_timeout(_Config) ->
    receive _Message -> ok after 1 -> ok end.

takes_own_message(_Config) ->
    self() ! my_message,
    my_message = receive_message().

leaves_process(_Config) ->
    Pid = spawn(fun() -> receive_message() end),
    true = is_process_alive(Pid),
    persistent_term:put({?MODULE, pid}, Pid).

finds_no_process(_Config) ->
    false = is_process_alive(persistent_term:get({?MODULE, pid})).

leaves_message(_Config) -> self() ! my_message.

finds_no_message(_Config) ->
    none = receive Message -> Message after 0 -> none end.

leaves_name(_Config) ->
    true = register(my_name, self()),
    true = register(my_other_name, spawn(fun() -> receive_message() end)).

finds_no_name(_Config) ->
    undefined = whereis(my_name),
    undefined = whereis(my_other_name).

calls_replaced_functions(_Config) ->
    ok = ct:log("text", []),
    infinity = ct:timetrap({seconds, 1}),
    8 = ct:get_config({?MODULE, my_key}, 8),
    {error, {"no such file or directory", "sasl.app"}} = application:start(sasl),
    {error, {not_started, sasl}} = application:stop(sasl).

scales_no_timetraps(_Config) ->
    1 = test_server:timetrap_scale_factor().

receive_message() ->
    receive Message -> Message end.
