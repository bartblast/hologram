defmodule Hologram.Test.StdlibCaseTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.StdlibCase,
    only: [
      assert_suite_passes: 3,
      before_elixir: 2,
      before_otp: 2,
      from_elixir: 2,
      from_otp: 2,
      problems: 3,
      stdlib_tag!: 1,
      summary: 2
    ]

  alias Hologram.Test.StdlibSources

  @cases [
    %{module: :my_module, name: :a, groups: []},
    %{module: :my_module, name: :b, groups: []},
    %{module: :my_module, name: :c, groups: []}
  ]

  # :a is in three places and :b in one.
  @grouped_cases [
    %{module: :my_module, name: :a, groups: []},
    %{module: :my_module, name: :a, groups: [%{id: 1, name: :outer}]},
    %{module: :my_module, name: :a, groups: [%{id: 1, name: :outer}, %{id: 2, name: :inner}]},
    %{module: :my_module, name: :b, groups: [%{id: 1, name: :outer}]}
  ]

  # :a is in both modules, :b and :c are in one each.
  @cases_in_modules [
    %{module: MyModule1, name: :a, groups: []},
    %{module: MyModule1, name: :b, groups: []},
    %{module: MyModule2, name: :a, groups: []},
    %{module: MyModule2, name: :c, groups: []}
  ]

  test "assert_suite_passes/3 raises for an ExUnit suite with a process per case" do
    expected_msg = ":own_process is only for Common Test suites, and my_test is an ExUnit one"

    assert_raise ArgumentError, expected_msg, fn ->
      assert_suite_passes({:elixir, "my_test"}, "my_dir", own_process: true)
    end
  end

  test "before_elixir/2" do
    case_list = [{"my reason", [:a]}]

    assert before_elixir("1.9.0", case_list) == []
    assert before_elixir(System.version(), case_list) == []
    assert before_elixir("1.1000.0", case_list) == case_list
  end

  test "before_otp/2" do
    release = String.to_integer(System.otp_release())
    case_list = [{"my reason", [:a]}]

    assert before_otp(release + 1, case_list) == case_list
    assert before_otp(release, case_list) == []
  end

  test "from_elixir/2" do
    case_list = [{"my reason", [:a]}]

    assert from_elixir("1.9.0", case_list) == case_list
    assert from_elixir(System.version(), case_list) == case_list
    assert from_elixir("1.1000.0", case_list) == []
  end

  describe "from_otp/2" do
    test "takes a major release" do
      release = String.to_integer(System.otp_release())
      case_list = [{"my reason", [:a]}]

      assert from_otp(release, case_list) == case_list
      assert from_otp(release + 1, case_list) == []
    end

    test "takes a list of modules" do
      release = String.to_integer(System.otp_release())

      assert from_otp(release, [:my_module]) == [:my_module]
      assert from_otp(release + 1, [:my_module]) == []
    end

    test "takes a full version" do
      version = StdlibSources.version(:otp)
      case_list = [{"my reason", [:a]}]

      assert from_otp(version, case_list) == case_list
      assert from_otp(version <> ".1", case_list) == []
    end

    test "compares the parts of a full version as numbers" do
      case_list = [{"my reason", [:a]}]

      assert from_otp("9.0", case_list) == case_list
      assert from_otp("#{System.otp_release()}.1000", case_list) == []
    end
  end

  describe "problems/3" do
    test "finds none when only the listed cases fail" do
      results = [result(:a, :passed), result(:b, {:failed, "my message"})]

      assert problems(@cases, results, failing: [{"my reason", [:b]}], not_run: [{"slow", [:c]}]) ==
               []
    end

    test "accepts a skipped case" do
      assert problems(@cases, [result(:a, {:skipped, :my_reason})], failing: [], not_run: []) ==
               []
    end

    test "finds a failed case that isn't listed" do
      results = [result(:a, {:failed, "my message"})]

      assert problems(@cases, results, failing: [], not_run: []) == [":a failed: my message"]
    end

    test "finds a case listed as failing that passed or was skipped" do
      results = [result(:a, :passed), result(:b, {:skipped, :my_reason})]

      assert problems(@cases, results, failing: [{"", [:a, :b]}], not_run: []) == [
               ":a is listed as failing, but it didn't fail",
               ":b is listed as failing, but it didn't fail"
             ]
    end

    test "accepts a case listed as failing that failed in only one of its groups" do
      results = [
        result(:a, :passed),
        result(:a, {:failed, "my message"}, [:outer]),
        result(:a, :passed, [:outer, :inner])
      ]

      assert problems(@grouped_cases, results, failing: [{"", [:a]}], not_run: []) == []
    end

    test "finds a case listed as failing that failed in none of its groups, once" do
      results = [
        result(:a, :passed),
        result(:a, {:skipped, :my_reason}, [:outer]),
        result(:a, :passed, [:outer, :inner])
      ]

      assert problems(@grouped_cases, results, failing: [{"", [:a]}], not_run: []) ==
               [":a is listed as failing, but it didn't fail"]
    end

    test "finds a case listed as failing that timed out, also when it failed in another of its groups" do
      results = [
        result(:a, {:failed, "my message"}),
        result(:a, {:failed, {:timeout, 1_000}}, [:outer]),
        result(:b, {:failed, {:timeout, 1_000}}, [:outer])
      ]

      assert problems(@grouped_cases, results, failing: [{"", [:a, :b]}], not_run: []) == [
               ":a in :outer is listed as failing, but it timed out, so list it as not run: " <>
                 "no answer within 1000 ms",
               ":b is listed as failing, but it timed out, so list it as not run: " <>
                 "no answer within 1000 ms"
             ]
    end

    test "finds a case that timed out and isn't listed" do
      results = [result(:a, {:failed, {:timeout, 1_000}})]

      assert problems(@cases, results, failing: [], not_run: []) == [
               ":a failed: no answer within 1000 ms"
             ]
    end

    test "accepts a case listed as failing that has no result" do
      assert problems(@cases, [result(:b, :passed)], failing: [{"", [:a]}], not_run: []) == []
    end

    test "names the groups of a failed case only when the case is in several places" do
      results = [
        result(:a, {:failed, "message 1"}),
        result(:a, {:failed, "message 2"}, [:outer]),
        result(:a, {:failed, "message 3"}, [:outer, :inner]),
        result(:b, {:failed, "message 4"}, [:outer])
      ]

      assert problems(@grouped_cases, results, failing: [], not_run: []) == [
               ":a failed: message 1",
               ":a in :outer failed: message 2",
               ":a in :outer > :inner failed: message 3",
               ":b failed: message 4"
             ]
    end

    test "finds a failed callback of the suite or a group, also when its name is listed" do
      results = [
        callback_result(:init_per_group, {:failed, "message 1"}, [:outer, :inner]),
        result(:b, :passed, [:outer]),
        callback_result(:end_per_suite, {:failed, "message 2"}, [])
      ]

      assert problems(@grouped_cases, results, failing: [{"", [:init_per_group]}], not_run: []) ==
               [
                 ":init_per_group in :outer > :inner failed: message 1",
                 ":end_per_suite failed: message 2",
                 ":init_per_group is listed, but isn't a case"
               ]
    end

    test "names the module of a failed callback when the suite has several" do
      results = [
        %{callback_result(:setup_all, {:failed, "my message"}, []) | module: MyModule2},
        result(:a, :passed, [], MyModule1)
      ]

      assert problems(@cases_in_modules, results, failing: [], not_run: []) == [
               ":setup_all in MyModule2 failed: my message"
             ]
    end

    test "accepts an end callback that was never called" do
      results = [
        result(:a, {:failed, "my message"}),
        callback_result(:end_per_suite, :not_called, [])
      ]

      assert problems(@cases, results, failing: [{"", [:a]}], not_run: []) == []
    end

    test "finds a suite without cases" do
      assert problems([], [], failing: [], not_run: []) == ["the suite has no cases"]
    end

    test "finds a listed name no case has, in both lists" do
      assert problems(@cases, [], failing: [{"", [:x]}], not_run: [{"", [:y]}]) ==
               [":x is listed, but isn't a case", ":y is listed, but isn't a case"]
    end

    test "finds a name listed more than once, in one list or across both" do
      assert problems(@cases, [], failing: [{"", [:a, :b]}, {"", [:a]}], not_run: [{"", [:b]}]) ==
               [":a is listed more than once", ":b is listed more than once"]
    end

    test "finds all of them together" do
      results = [result(:a, {:failed, "my message"}), result(:b, :passed)]

      assert problems(@cases, results, failing: [{"", [:b, :x]}], not_run: [{"", [:c, :c]}]) == [
               ":a failed: my message",
               ":b is listed as failing, but it didn't fail",
               ":x is listed, but isn't a case",
               ":c is listed more than once"
             ]
    end

    test "covers a case only in the module it's listed with" do
      results = [
        result(:a, {:failed, "message 1"}, [], MyModule1),
        result(:a, {:failed, "message 2"}, [], MyModule2)
      ]

      assert problems(@cases_in_modules, results, failing: [{"", [{MyModule1, :a}]}], not_run: []) ==
               [":a in MyModule2 failed: message 2"]
    end

    test "accepts a listed case that passes in another module" do
      results = [
        result(:a, :passed, [], MyModule1),
        result(:a, {:failed, "my message"}, [], MyModule2)
      ]

      opts = [failing: [{"", [{MyModule2, :a}]}], not_run: [{"", [{MyModule1, :b}]}]]

      assert problems(@cases_in_modules, results, opts) == []
    end

    test "finds a case listed with its module that didn't fail there" do
      results = [
        result(:a, :passed, [], MyModule1),
        result(:b, :passed, [], MyModule1),
        result(:a, {:failed, "my message"}, [], MyModule2)
      ]

      failing = [{"", [{MyModule1, :a}, {MyModule1, :b}, {MyModule2, :a}]}]

      assert problems(@cases_in_modules, results, failing: failing, not_run: []) == [
               ":a in MyModule1 is listed as failing, but it didn't fail",
               ":b is listed as failing, but it didn't fail"
             ]
    end

    test "finds a case listed with its module that timed out" do
      results = [
        result(:a, {:failed, {:timeout, 1_000}}, [], MyModule1),
        result(:a, :passed, [], MyModule2)
      ]

      assert problems(@cases_in_modules, results, failing: [{"", [{MyModule1, :a}]}], not_run: []) ==
               [
                 ":a in MyModule1 is listed as failing, but it timed out, so list it as not run: " <>
                   "no answer within 1000 ms"
               ]
    end

    test "finds a case listed with a module that doesn't have it" do
      opts = [failing: [{"", [{MyModule2, :b}]}], not_run: [{"", [{MyModule3, :a}]}]]

      assert problems(@cases_in_modules, [], opts) == [
               "{MyModule2, :b} is listed, but isn't a case",
               "{MyModule3, :a} is listed, but isn't a case"
             ]
    end

    test "finds a name listed without its module that several modules have, in both lists" do
      results = [
        result(:a, {:failed, "message 1"}, [], MyModule1),
        result(:a, {:failed, "message 2"}, [], MyModule2)
      ]

      problem = ":a is in several modules, so list it with its module, like {MyModule1, :a}"

      assert problems(@cases_in_modules, results, failing: [{"", [:a]}], not_run: []) == [problem]
      assert problems(@cases_in_modules, [], failing: [], not_run: [{"", [:a]}]) == [problem]
    end

    test "finds a case listed both by its name and with its module" do
      opts = [failing: [{"", [:a, :b]}], not_run: [{"", [{MyModule2, :a}, {MyModule1, :b}]}]]

      assert problems(@cases_in_modules, [], opts) == [
               ":a is in several modules, so list it with its module, like {MyModule1, :a}",
               ":a in MyModule2 is listed more than once",
               ":b is listed more than once"
             ]
    end
  end

  describe "stdlib_tag!/1" do
    test "is true without a CI job" do
      assert stdlib_tag!(async: false) == true
    end

    test "is the CI job" do
      assert stdlib_tag!(async: false, ci_job: :bs_utf) == :bs_utf
      assert stdlib_tag!(async: false, ci_job: :slow_1) == :slow_1
      assert stdlib_tag!(async: false, ci_job: :slow_2) == :slow_2
    end

    test "raises for an unknown CI job" do
      expected_msg = "unknown :ci_job :slwo, expected one of: [:bs_utf, :slow_1, :slow_2]"

      assert_raise ArgumentError, expected_msg, fn ->
        stdlib_tag!(async: false, ci_job: :slwo)
      end
    end
  end

  describe "summary/2" do
    test "counts the cases by status, and lists the skipped ones" do
      results = [
        result(:a, :passed),
        result(:a, {:skipped, :my_reason}, [:outer]),
        result(:b, {:failed, "my message"}, [:outer])
      ]

      assert summary(@grouped_cases, results) ==
               "1 passed, 1 failed, 1 skipped, 1 not run\n  skipped :a in :outer: :my_reason"
    end

    test "names the module of a skipped case only when several modules have the name" do
      results = [
        result(:b, {:skipped, :reason_1}, [], MyModule1),
        result(:a, {:skipped, :reason_2}, [], MyModule2)
      ]

      assert summary(@cases_in_modules, results) ==
               "0 passed, 0 failed, 2 skipped, 2 not run\n" <>
                 "  skipped :b: :reason_1\n" <>
                 "  skipped :a in MyModule2: :reason_2"
    end

    test "counts the failed callbacks apart from the cases" do
      results = [
        callback_result(:init_per_group, {:failed, "my message"}, [:outer]),
        result(:a, :passed),
        callback_result(:end_per_suite, {:failed, "my message"}, [])
      ]

      assert summary(@cases, results) ==
               "1 passed, 0 failed, 0 skipped, 2 not run, 2 callbacks failed"
    end

    test "lists the end callbacks that were never called, without counting them as failed" do
      results = [
        result(:a, :passed),
        result(:b, {:skipped, :my_reason}, [:outer]),
        callback_result(:end_per_group, :not_called, [:outer, :inner]),
        callback_result(:end_per_suite, :not_called, [])
      ]

      assert summary(@grouped_cases, results) ==
               "1 passed, 0 failed, 1 skipped, 2 not run\n" <>
                 "  skipped :b: :my_reason\n" <>
                 "  never called because of a new browser: :end_per_group in :outer > :inner\n" <>
                 "  never called because of a new browser: :end_per_suite"
    end
  end

  defp callback_result(name, status, groups),
    do: %{result(name, status, groups) | callback?: true}

  defp result(name, status, groups \\ [], module \\ :my_module) do
    %{
      module: module,
      name: name,
      groups: groups,
      callback?: false,
      status: status,
      time_ms: 1
    }
  end
end
