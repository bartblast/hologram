-module(callbacks_SUITE).

-compile(export_all).

all() ->
    [case_gets_config, end_gets_config, init_returns_skip, init_returns_skipped, init_throws_skip,
     init_exits_with_skip, init_skips_and_saves, init_raises, init_raises_skip,
     init_throws, init_returns_failure, init_returns_no_list, init_returns_other_items, skips,
     skips_and_end_raises, skips_and_end_returns_failure, end_raises,
     end_throws_skip, end_returns_failure, end_returns_other_value, fails_and_end_raises,
     fails_and_end_returns_failure].

init_per_testcase(init_returns_skip, _Config) -> {skip, "returned"};
init_per_testcase(init_returns_skipped, _Config) -> {skipped, "returned"};
init_per_testcase(init_throws_skip, _Config) -> throw({skip, "thrown"});
init_per_testcase(init_exits_with_skip, _Config) -> exit({skipped, "exited"});
init_per_testcase(init_skips_and_saves, _Config) -> {skip_and_save, "saved", [{my_key, 1}]};
init_per_testcase(init_raises, _Config) -> error(badarg);
init_per_testcase(init_raises_skip, _Config) -> error({skip, "raised"});
init_per_testcase(init_throws, _Config) -> throw(my_reason);
init_per_testcase(init_returns_failure, _Config) -> {fail, my_reason};
init_per_testcase(init_returns_no_list, _Config) -> ok;
init_per_testcase(init_returns_other_items, Config) -> [my_item | Config];
init_per_testcase(Name, Config) -> [{case_name, Name} | Config].

end_per_testcase(end_gets_config, Config) -> {fail, Config};
end_per_testcase(skips_and_end_raises, _Config) -> error(badarg);
end_per_testcase(skips_and_end_returns_failure, _Config) -> {fail, my_reason};
end_per_testcase(end_raises, _Config) -> error(badarg);
end_per_testcase(end_throws_skip, _Config) -> throw({skip, "thrown"});
end_per_testcase(end_returns_failure, _Config) -> {fail, my_reason};
end_per_testcase(end_returns_other_value, _Config) -> {skip, "ignored"};
end_per_testcase(fails_and_end_raises, _Config) -> error(badarg);
end_per_testcase(fails_and_end_returns_failure, _Config) -> {fail, my_reason};
end_per_testcase(_Name, _Config) -> ok.

case_gets_config([{case_name, case_gets_config}, {data_dir, _}, {priv_dir, _}]) -> ok.

end_gets_config(_Config) -> ok.

init_returns_skip(_Config) -> ok.

init_returns_skipped(_Config) -> ok.

init_throws_skip(_Config) -> ok.

init_exits_with_skip(_Config) -> ok.

init_skips_and_saves(_Config) -> ok.

init_raises(_Config) -> ok.

init_raises_skip(_Config) -> ok.

init_throws(_Config) -> ok.

init_returns_failure(_Config) -> ok.

init_returns_no_list(_Config) -> ok.

init_returns_other_items(_Config) -> ok.

skips(_Config) -> {skip, "case"}.

skips_and_end_raises(_Config) -> {skip, "case"}.

skips_and_end_returns_failure(_Config) -> {skip, "case"}.

end_raises(_Config) -> ok.

end_throws_skip(_Config) -> ok.

end_returns_failure(_Config) -> ok.

end_returns_other_value(_Config) -> ok.

fails_and_end_raises(_Config) -> exit(case_reason).

fails_and_end_returns_failure(_Config) -> exit(case_reason).
