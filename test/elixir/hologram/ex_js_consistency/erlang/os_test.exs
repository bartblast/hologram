defmodule Hologram.ExJsConsistency.Erlang.OsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/os_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @zero_in_list_msg ~s'"\\0" characters is not allowed in environment variable names or values'

  # The BEAM's environment is real and shared by every test, so each test puts unique names and
  # unsets them when done.
  defp env_name do
    name = ~c"HOLOGRAM_OS_TEST_#{System.unique_integer([:positive])}"
    on_exit(fn -> :os.unsetenv(name) end)
    name
  end

  defp frame_of(fun) do
    fun.()
  rescue
    _error -> hd(wrap_term(__STACKTRACE__))
  end

  # The JS test file also has client-only tests: a valid command raises ArgumentError on the client,
  # which has no shell, while the BEAM would run it.
  describe "cmd/1" do
    for {name, command} <- [
          {"a binary", "ls"},
          {"an integer", 5},
          {"an improper list", [?a | ?b]},
          {"an improper nested list", [[?a | ?b]]},
          {"an atom in the list", [:a]},
          {"a binary in the list", ["a"]},
          {"a float in the list", [1.0]},
          {"a negative integer in the list", [-1]},
          {"a zero before a character", [?a, 0, ?b]},
          {"a zero before a nested character", [0, [1]]},
          {"a zero before an improper tail", [0 | 0]},
          {"an atom with a zero before a character", :"a\0b"},
          {"an atom after a nested list that ends in a zero", [[0], :a]},
          {"an improper tail after a nested list that ends in a zero", [[0] | ?a]}
        ] do
      test "raises ArgumentError when the command is invalid: #{name}" do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not a list of characters"),
                     {:os, :cmd, [unquote(Macro.escape(command))]}
      end
    end

    test "error frame carries args and error_info" do
      command = wrap_term(5)

      # The server implements this function in Erlang code inside os.erl, so its frame location also
      # carries the corresponding file and line, which the client doesn't mirror.
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeExec
      assert {:os, :cmd, [5], location} = frame_of(fn -> :os.cmd(command) end)

      assert location[:error_info] == %{module: :erl_kernel_errors}
    end
  end

  describe "cmd/2" do
    test "raises ArgumentError when the command is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:os, :cmd, ["ls", %{}]}
    end

    test "raises ArgumentError when the options are not a map" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a map"),
                   {:os, :cmd, [~c"ls", []]}
    end

    test "checks the options before the command" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a map"),
                   {:os, :cmd, [5, :x]}
    end

    test "checks the command before the option values" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list of characters"),
                   {:os, :cmd, [5, %{max_size: :x}]}
    end

    test "error frame carries args and error_info" do
      command = wrap_term(5)
      options = wrap_term([])

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeExec
      assert {:os, :cmd, [5, []], location} = frame_of(fn -> :os.cmd(command, options) end)

      assert location[:error_info] == %{cause: :badopt, module: :erl_kernel_errors}
    end
  end

  describe "env/0" do
    test "lists the variables that were put" do
      name_1 = env_name()
      name_2 = env_name()

      :os.putenv(name_2, ~c"2")
      :os.putenv(name_1, ~c"1")

      env = :os.env()

      assert List.keyfind(env, name_1, 0) == {name_1, ~c"1"}
      assert List.keyfind(env, name_2, 0) == {name_2, ~c"2"}
    end
  end

  describe "getenv/1" do
    test "returns false when the variable is missing" do
      assert :os.getenv(env_name()) == false
    end

    test "returns the value of a variable that was put" do
      name = env_name()
      :os.putenv(name, [322, ~c"b"])

      assert :os.getenv(name) == [322, 98]
    end

    test "raises ArgumentError when the name is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:os, :getenv, [:a]}
    end
  end

  describe "getpid/0" do
    test "returns the OS pid as a charlist of digits" do
      result = :os.getpid()

      assert result != []
      assert Enum.all?(result, &(&1 in ?0..?9))
    end
  end

  describe "perf_counter/0" do
    test "returns the performance counter in nanoseconds" do
      first = :os.perf_counter()
      second = :os.perf_counter()

      assert is_integer(first)
      assert second >= first
    end
  end

  describe "putenv/2" do
    test "returns true" do
      assert :os.putenv(env_name(), ~c"value") == true
    end

    test "accepts an empty value" do
      name = env_name()
      :os.putenv(name, [])

      assert :os.getenv(name) == []
    end

    test "accepts a value with =" do
      name = env_name()
      :os.putenv(name, ~c"a=b")

      assert :os.getenv(name) == ~c"a=b"
    end

    test "accepts an empty name" do
      on_exit(fn -> :os.unsetenv([]) end)
      :os.putenv([], ~c"e")

      assert :os.getenv([]) == ~c"e"
    end

    test "raises ArgumentError when the name is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(
                     1,
                     ~s'"=" characters is not allowed in environment variable names'
                   ),
                   {:os, :putenv, [~c"A=B", ~c"value"]}
    end

    test "raises ArgumentError when the value is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   {:os, :putenv, [~c"NAME", :a]}
    end

    test "raises ArgumentError when both the name and the value are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([{1, "not a list"}, {2, @zero_in_list_msg}]),
                   {:os, :putenv, [:a, [0]]}
    end

    test "error frame carries args and error_info" do
      name = wrap_term(:a)
      value = wrap_term(:b)

      assert frame_of(fn -> :os.putenv(name, value) end) ==
               {:os, :putenv, [:a, :b], [error_info: %{module: :erl_kernel_errors}]}
    end
  end

  describe "set_signal/2" do
    # The test VM already handles these, so they stay on :handle.
    for signal <- [:sigcont, :sigquit, :sigterm, :sigusr1, :sigwinch] do
      @tag :skip_on_windows
      test "returns :ok for #{signal}" do
        assert :os.set_signal(unquote(signal), :handle) == :ok
      end
    end

    for signal <- [:sigabrt, :sigalrm, :sighup, :sigstop, :sigtstp, :sigusr2] do
      @tag :skip_on_windows
      test "returns :ok for #{signal}" do
        on_exit(fn -> :os.set_signal(unquote(signal), :default) end)

        assert :os.set_signal(unquote(signal), :handle) == :ok
      end
    end

    # The VM starts with this one ignored, so it goes back to :ignore instead of :default.
    @tag :skip_on_windows
    test "returns :ok for sigchld" do
      on_exit(fn -> :os.set_signal(:sigchld, :ignore) end)

      assert :os.set_signal(:sigchld, :handle) == :ok
    end

    for option <- [:default, :handle, :ignore] do
      @tag :skip_on_windows
      test "returns :ok for the #{option} option" do
        on_exit(fn -> :os.set_signal(:sigusr2, :default) end)

        assert :os.set_signal(:sigusr2, unquote(option)) == :ok
      end
    end

    test "raises ArgumentError when the signal can't be set" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid signal name"),
                   {:os, :set_signal, [:sigkill, :handle]}
    end

    test "raises ArgumentError when the signal is an unknown atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid signal name"),
                   {:os, :set_signal, [:bad, :ignore]}
    end

    test "raises ArgumentError when the signal is not an atom" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an atom"),
                   {:os, :set_signal, [1, :ignore]}
    end

    test "raises ArgumentError when the option is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "invalid signal handling option"),
                   {:os, :set_signal, [:sigterm, :bad]}
    end

    test "raises ArgumentError when both the signal and the option are invalid" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {1, "not an atom"},
                     {2, "invalid signal handling option"}
                   ]),
                   {:os, :set_signal, [1, 2]}
    end
  end

  describe "system_time/0" do
    test "returns current system time in native time unit (nanoseconds)" do
      before_ns = :os.system_time(:nanosecond)
      result = :os.system_time()
      after_ns = :os.system_time(:nanosecond)

      assert is_integer(result)
      assert result >= before_ns
      assert result <= after_ns
    end
  end

  describe "system_time/1" do
    test "with valid atom unit" do
      assert is_integer(:os.system_time(:second))
    end

    test "with valid integer unit" do
      assert is_integer(:os.system_time(1000))
    end

    test "applies time unit conversion" do
      micro = :os.system_time(:microsecond)
      nano = :os.system_time(:nanosecond)

      # Allow small timing drift between calls
      assert nano >= micro * 999
      assert nano <= micro * 1001 + 1000
    end

    test "raises ArgumentError when argument is not atom or integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:os, :system_time, [1.0]}
    end

    test "raises ArgumentError when atom argument is not a valid time unit" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:os, :system_time, [:invalid]}
    end

    test "raises ArgumentError when integer argument is 0" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:os, :system_time, [0]}
    end

    test "raises ArgumentError when integer argument is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "invalid time unit"),
                   {:os, :system_time, [-1]}
    end

    test "error frame carries args and error_info" do
      unit = wrap_term(:invalid)

      top_frame =
        try do
          :os.system_time(unit)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:os, :system_time, [:invalid], [error_info: %{module: :erl_kernel_errors}]}
    end
  end

  describe "timestamp/0" do
    test "returns the OS system time as {MegaSecs, Secs, MicroSecs}" do
      before = :os.system_time(:microsecond)
      {mega_secs, secs, micro_secs} = :os.timestamp()
      after_micro = :os.system_time(:microsecond)

      assert secs in 0..999_999
      assert micro_secs in 0..999_999

      micro = mega_secs * 1_000_000_000_000 + secs * 1_000_000 + micro_secs

      assert micro >= before
      assert micro <= after_micro
    end
  end

  describe "unsetenv/1" do
    test "removes the variable" do
      name = env_name()
      :os.putenv(name, ~c"value")

      assert :os.unsetenv(name) == true
      assert :os.getenv(name) == false
    end

    test "returns true when the variable is missing" do
      assert :os.unsetenv(env_name()) == true
    end

    test "raises ArgumentError when the name is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, @zero_in_list_msg),
                   {:os, :unsetenv, [[65, 0]]}
    end
  end
end
