-module(output_SUITE).

-compile(export_all).

all() ->
    [
        passes,
        fails,
        fails_after_passes,
        fails_without_output,
        returns_failure,
        skips,
        fails_in_init,
        fails_in_end,
        prints_from_other_process,
        prints_long_text,
        prints_lines,
        prints_line_break,
        waits_in_line
    ].

init_per_testcase(fails_in_init, _Config) ->
    io:format("init~n"),
    error(my_error);
init_per_testcase(returns_failure, Config) ->
    io:format("init~n"),
    Config;
init_per_testcase(_Case, Config) ->
    Config.

end_per_testcase(returns_failure, _Config) ->
    io:format("end~n");
end_per_testcase(fails_in_end, _Config) ->
    io:format("end~n"),
    {fail, my_reason};
end_per_testcase(_Case, _Config) ->
    ok.

passes(_Config) -> io:format("passes~n").

fails(_Config) ->
    io:format("no line end, "),
    io:format(standard_error, "żółć 😀~n", []),
    error(my_error).

%% Shows only its own text.
fails_after_passes(_Config) ->
    io:format("second~n"),
    exit(my_reason).

fails_without_output(_Config) -> error(my_error).

returns_failure(_Config) ->
    io:format("case~n"),
    {fail, my_reason}.

skips(_Config) ->
    io:format("skips~n"),
    throw({skip, my_reason}).

fails_in_init(_Config) -> ok.

fails_in_end(_Config) -> io:format("case~n").

prints_from_other_process(_Config) ->
    {Pid, Ref} = spawn_monitor(fun() -> io:format("other~n") end),
    receive {'DOWN', Ref, process, Pid, _} -> error(my_error) end.

%% An emoji is two characters in JS, so the cut, 10,000 characters before the end, falls inside one.
prints_long_text(_Config) ->
    io:format("~ts", [[lists:duplicate(10000, 16#1F600), $a]]),
    error(my_error).

prints_lines(_Config) ->
    io:format("a~nb"),
    io:format("c~n~nd"),
    io:format(standard_error, "e~n", []),
    io:format("f"),
    error(my_error).

prints_line_break(_Config) ->
    io:nl(),
    error(my_error).

%% The unfinished line is shown while the case waits.
waits_in_line(_Config) ->
    io:format("a"),
    receive after 100 -> ok end,
    io:format("b"),
    error(my_error).
