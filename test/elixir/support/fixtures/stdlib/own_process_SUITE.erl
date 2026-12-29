-module(own_process_SUITE).

%% Not export_all, since not_exported/1 has to stay out.
-export([all/0, init_per_testcase/2, end_per_testcase/2]).
-export([has_own_process/1, waits_for_message/1, waits_with_timeout/1, raises/1, gets_exit_signal/1,
         waits_forever/1, passes_after_wait/1, leaves_process_and_message/1,
         finds_no_process_or_message/1]).

all() ->
    [has_own_process, waits_for_message, waits_with_timeout, raises, gets_exit_signal, waits_forever,
     passes_after_wait, not_exported, leaves_process_and_message, finds_no_process_or_message].

init_per_testcase(Case, Config) ->
    undefined = put(case_name, Case),
    [{init_pid, self()} | Config].

%% Has the dictionary of init_per_testcase, also after a case that failed.
end_per_testcase(Case, Config) ->
    Case = get(case_name),
    true = proplists:get_value(init_pid, Config) =:= self(),
    ok.

%% The wait makes the case pausable.
has_own_process(Config) ->
    undefined = get(case_name),
    false = proplists:get_value(init_pid, Config) =:= self(),
    none = receive Message -> Message after 0 -> none end.

waits_for_message(_Config) ->
    Case = self(),
    Pid = spawn(fun() -> receive {Case, ping} -> Case ! {self(), pong} end end),
    Pid ! {Case, ping},
    receive {Pid, pong} -> ok end.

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
%% runs the callbacks, and one is to the case itself.
leaves_process_and_message(Config) ->
    Pid = spawn(fun() -> receive_message() end),
    true = is_process_alive(Pid),
    persistent_term:put({?MODULE, pid}, Pid),
    proplists:get_value(init_pid, Config) ! my_message,
    self() ! my_message.

finds_no_process_or_message(Config) ->
    false = is_process_alive(persistent_term:get({?MODULE, pid})),
    {messages, []} = process_info(proplists:get_value(init_pid, Config), messages),
    none = receive Message -> Message after 0 -> none end.

receive_message() ->
    receive Message -> Message end.
