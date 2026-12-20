-module(fixture_SUITE).

-include_lib("common_test/include/ct.hrl").
-include("fixture.hrl").

-compile(export_all).

all() ->
    [first, {group, outer}, {testcase, with_props, [{timetrap, 1000}]}, {group, flat, [parallel]},
     {group, top_no_props}, {group, overridden, default, [{nested, [parallel]}]}].

groups() ->
    [{flat, [], [in_flat, first]},
     {outer, [sequence], [in_outer, {inner, [], [in_inner]}, {no_props, [in_no_props]}, {group, flat}]},
     {overridden, [], [{nested, [], [in_overridden]}]},
     {top_no_props, [in_top_no_props]}].

first(Config) when is_list(Config) -> ?FIXTURE_VALUE = helper().

in_flat(_Config) -> ok.

in_inner(_Config) -> ok.

in_no_props(_Config) -> ok.

in_outer(_Config) -> ok.

in_overridden(_Config) -> ok.

in_top_no_props(_Config) -> ok.

with_props(_Config) -> ok.

helper() -> fixture.
