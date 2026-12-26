-module(apps_SUITE).

-compile(export_all).

all() -> [passes].

init_per_suite(Config) ->
    {error, {"no such file or directory", "sasl.app"}} = application:start(sasl),
    Config.

end_per_suite(_Config) ->
    {error, {not_started, sasl}} = application:stop(sasl),
    ok.

passes(_Config) -> ok.
