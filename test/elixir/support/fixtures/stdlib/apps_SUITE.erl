-module(apps_SUITE).

-compile(export_all).

all() -> [passes].

init_per_suite(Config) ->
    {error, {"no such file or directory", "sasl.app"}} = application:start(sasl),
    Config.

passes(_Config) -> ok.
