-module(own_process_SUITE).

%% Not export_all, since not_exported/1 has to stay out.
-export([all/0, init_per_suite/1, init_per_testcase/2, end_per_testcase/2]).
-export([has_own_process/1, has_own_process_without_wait/1, waits_for_message/1,
         waits_with_timeout/1, raises/1, gets_exit_signal/1, waits_forever/1, passes_after_wait/1,
         leaves_process_and_message/1, finds_no_process_or_message/1, gets_process_status/1,
         sets_backtrace_depth/1, finds_default_backtrace_depth/1, gets_no_allocator_info/1,
         gets_no_blocks_size/1, gets_no_memory/1, doesnt_force_ets_traps/1, gets_time_zone/1,
         sleeps/1]).

all() ->
    [has_own_process, has_own_process_without_wait, waits_for_message, waits_with_timeout, raises,
     gets_exit_signal, waits_forever, passes_after_wait, not_exported, leaves_process_and_message,
     finds_no_process_or_message, gets_process_status, sets_backtrace_depth,
     finds_default_backtrace_depth, gets_no_allocator_info, gets_no_blocks_size, gets_no_memory,
     doesnt_force_ets_traps, gets_time_zone, sleeps].

%% Runs in the root process.
init_per_suite(Config) -> [{root_pid, self()} | Config].

%% Has a process of its own, which can wait.
init_per_testcase(Case, Config) ->
    false = proplists:get_value(root_pid, Config) =:= self(),
    ok = exchange_messages(),
    undefined = put(case_name, Case),
    [{init_pid, self()} | Config].

%% Has a process of its own, which can wait, also after a case that failed.
end_per_testcase(_Case, Config) ->
    undefined = get(case_name),
    false = proplists:get_value(root_pid, Config) =:= self(),
    false = proplists:get_value(init_pid, Config) =:= self(),
    exchange_messages().

%% The wait makes the case pausable.
has_own_process(Config) ->
    undefined = get(case_name),
    false = proplists:get_value(init_pid, Config) =:= self(),
    none = receive Message -> Message after 0 -> none end.

%% Can't pause, so it's compiled to a plain function. A call of proplists:get_value/2 would make it
%% pausable.
has_own_process_without_wait([{init_pid, InitPid} | _]) ->
    undefined = get(case_name),
    false = InitPid =:= self(),
    ok.

waits_for_message(_Config) -> exchange_messages().

waits_with_timeout(_Config) ->
    receive _Message -> ct:fail(unexpected_message) after 20 -> ok end.

raises(_Config) ->
    receive _Message -> ok after 1 -> error(badarg) end.

gets_exit_signal(_Config) ->
    spawn_link(fun() -> exit(my_reason) end),
    receive_message().

waits_forever(_Config) -> receive_message().

passes_after_wait(_Config) -> ok.

not_exported(_Config) -> receive_message().

%% The case after it doesn't find the process or the messages. One message is to the root process, which
%% runs the suite's callbacks, and one is to the case itself.
leaves_process_and_message(Config) ->
    Pid = spawn(fun() -> receive_message() end),
    true = is_process_alive(Pid),
    persistent_term:put({?MODULE, pid}, Pid),
    proplists:get_value(root_pid, Config) ! my_message,
    self() ! my_message.

finds_no_process_or_message(Config) ->
    false = is_process_alive(persistent_term:get({?MODULE, pid})),
    {messages, []} = process_info(proplists:get_value(root_pid, Config), messages),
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

receive_message() ->
    receive Message -> Message end.
