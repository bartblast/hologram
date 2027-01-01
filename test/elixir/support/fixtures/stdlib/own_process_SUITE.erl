-module(own_process_SUITE).

%% Not export_all, since not_exported/1 has to stay out.
-export([all/0, init_per_suite/1, end_per_suite/1, init_per_testcase/2, end_per_testcase/2]).
-export([shares_process/1, shares_process_without_wait/1, waits_for_message/1,
         waits_with_timeout/1, raises/1, throws/1, exits/1, gets_exit_signal/1, hibernates/1,
         ran_end_callbacks/1, waits_forever/1, passes_after_wait/1,
         leaves_process_and_message/1, finds_no_process_or_message/1, gets_process_status/1,
         sets_backtrace_depth/1, finds_default_backtrace_depth/1, gets_no_allocator_info/1,
         gets_no_blocks_size/1, gets_no_memory/1, doesnt_force_ets_traps/1, gets_time_zone/1,
         sleeps/1]).
-export([return_ok/0]).

all() ->
    [shares_process, shares_process_without_wait, waits_for_message, waits_with_timeout, raises,
     throws, exits, gets_exit_signal, hibernates, ran_end_callbacks, waits_forever,
     passes_after_wait, not_exported, leaves_process_and_message, finds_no_process_or_message,
     gets_process_status, sets_backtrace_depth, finds_default_backtrace_depth,
     gets_no_allocator_info, gets_no_blocks_size, gets_no_memory, doesnt_force_ets_traps,
     gets_time_zone, sleeps].

%% Has a process of its own, which can wait.
init_per_suite(Config) ->
    false = is_root_process(),
    ok = exchange_messages(),
    Config.

end_per_suite(_Config) ->
    false = is_root_process(),
    exchange_messages().

%% Runs in the process of the case, which can wait.
init_per_testcase(Case, Config) ->
    false = is_root_process(),
    ok = exchange_messages(),
    undefined = put(case_name, Case),
    my_table = ets:new(my_table, [named_table]),
    [self() ! from_init || Case =:= shares_process],
    [self() ! for_end || lists:member(Case, [shares_process, throws, exits, hibernates])],
    [{init_pid, self()} | Config].

%% Saves what it finds for ran_end_callbacks/1, since the result of a case that failed hides the one
%% of its end callback.
end_per_testcase(Case, Config) ->
    IsSameProcess = proplists:get_value(init_pid, Config) =:= self(),
    Message = receive for_end -> for_end after 0 -> none end,
    Found = {IsSameProcess, get(case_name), ets:info(my_table, size), Message},
    ok = exchange_messages(),
    persistent_term:put({?MODULE, Case}, Found).

%% The wait makes the case pausable.
shares_process(Config) ->
    shares_process = get(case_name),
    true = proplists:get_value(init_pid, Config) =:= self(),
    0 = ets:info(my_table, size),
    from_init = receive_message(),
    true = ets:insert(my_table, {my_key}).

%% Can't pause, so it's compiled to a plain function. A call of proplists:get_value/2 would make it
%% pausable.
shares_process_without_wait([{init_pid, InitPid} | _]) ->
    shares_process_without_wait = get(case_name),
    true = InitPid =:= self(),
    ok.

waits_for_message(_Config) -> exchange_messages().

waits_with_timeout(_Config) ->
    receive _Message -> ct:fail(unexpected_message) after 20 -> ok end.

raises(_Config) ->
    receive _Message -> ok after 1 -> error(badarg) end.

throws(_Config) -> throw(my_reason).

exits(_Config) -> exit(my_reason).

gets_exit_signal(_Config) ->
    spawn_link(fun() -> exit(my_reason) end),
    receive_message().

%% The process ends when the function returns, so the case never does, and it fails as on the BEAM.
hibernates(_Config) ->
    self() ! my_message,
    erlang:hibernate(?MODULE, return_ok, []).

return_ok() -> ok.

%% A case that failed shares its process with end_per_testcase too, unless the process ended.
ran_end_callbacks(_Config) ->
    {true, shares_process, 1, for_end} = persistent_term:get({?MODULE, shares_process}),
    {true, raises, 0, none} = persistent_term:get({?MODULE, raises}),
    [{true, Case, 0, for_end} = persistent_term:get({?MODULE, Case}) || Case <- [throws, exits]],
    [{false, undefined, undefined, none} = persistent_term:get({?MODULE, Case})
     || Case <- [gets_exit_signal, hibernates]],
    ok.

waits_forever(_Config) -> receive_message().

passes_after_wait(_Config) -> ok.

not_exported(_Config) -> receive_message().

%% The case after it doesn't find the process or the message.
leaves_process_and_message(_Config) ->
    Pid = spawn(fun() -> receive_message() end),
    true = is_process_alive(Pid),
    persistent_term:put({?MODULE, pid}, Pid),
    self() ! my_message.

finds_no_process_or_message(_Config) ->
    false = is_process_alive(persistent_term:get({?MODULE, pid})),
    none = receive Message -> Message after 0 -> none end.

gets_process_status(_Config) ->
    {Pid, Ref} = spawn_monitor(fun() -> receive stop -> ok end end),
    runnable = erts_debug:get_internal_state({process_status, Pid}),
    receive after 1 -> ok end,
    waiting = erts_debug:get_internal_state({process_status, Pid}),
    running = erts_debug:get_internal_state({process_status, self()}),
    Pid ! stop,
    receive {'DOWN', Ref, process, Pid, normal} -> ok end,
    undefined = erts_debug:get_internal_state({process_status, Pid}).

%% The case after it finds the default depth.
sets_backtrace_depth(_Config) ->
    8 = erlang:system_flag(backtrace_depth, 3),
    3 = erlang:system_flag(backtrace_depth, 4),
    ok.

finds_default_backtrace_depth(_Config) ->
    8 = erlang:system_flag(backtrace_depth, 8),
    ok.

gets_no_allocator_info(_Config) ->
    2 = erts_internal:no_aux_work_threads(),
    Ref = make_ref(),
    true = erlang:system_info({memory_internal, Ref, [fix_alloc]}),
    [{fix_alloc, false}] = receive {Ref, _, Info} -> Info end,
    {'EXIT', {badarg, _}} = catch erlang:system_info({memory_internal, Ref, [other_alloc]}),
    1 = erlang:system_info(schedulers).

gets_no_blocks_size(_Config) ->
    undefined = erts_debug:alloc_blocks_size(ets_alloc),
    ok.

gets_no_memory(_Config) ->
    {'EXIT', {notsup, _}} = catch erlang:memory(ets),
    ok.

doesnt_force_ets_traps(_Config) ->
    notsup = erts_debug:set_internal_state(ets_force_trap, true),
    true = erts_debug:set_internal_state(available_internal_state, true),
    ok.

gets_time_zone(_Config) ->
    "CET\n" = os:cmd("date '+%Z'"),
    {'EXIT', {badarg, _}} = catch os:cmd("date"),
    ok.

%% Takes a number of milliseconds or a time with its unit.
sleeps(_Config) ->
    ok = ct:sleep(1),
    ok = ct:sleep({seconds, 0.001}).

%% Waits for the answer of another process.
exchange_messages() ->
    Caller = self(),
    Pid = spawn(fun() -> receive {Caller, ping} -> Caller ! {self(), pong} end end),
    Pid ! {Caller, ping},
    receive {Pid, pong} -> ok end.

is_root_process() -> pid_to_list(self()) =:= "<0.0.0>".

receive_message() ->
    receive Message -> Message end.
