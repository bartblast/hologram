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

    test "accepts a deep list name" do
      name = env_name()
      :os.putenv(name, ~c"x")

      {prefix, suffix} = Enum.split(name, 2)

      assert :os.getenv([prefix, [suffix]]) == ~c"x"
    end

    test "raises ArgumentError when the name is invalid" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not a list"),
                   {:os, :getenv, [:a]}
    end

    test "error frame carries args and error_info" do
      name = wrap_term(:a)

      assert frame_of(fn -> :os.getenv(name) end) ==
               {:os, :getenv, [:a], [error_info: %{module: :erl_kernel_errors}]}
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

  describe "type/0" do
    test "returns OS family and OS name" do
      assert {family, name} = :os.type()

      assert family in [:win32, :unix]
      assert is_atom(name)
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

    test "error frame carries args and error_info" do
      name = wrap_term(:a)

      assert frame_of(fn -> :os.unsetenv(name) end) ==
               {:os, :unsetenv, [:a], [error_info: %{module: :erl_kernel_errors}]}
    end
  end
end
