defmodule Hologram.ExJsConsistency.Erlang.GlobalTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/global_test.mjs
  Always update both together.
  """

  # Not async, since the tests set an env of the kernel application and capture the log.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureLog

  @moduletag :consistency

  @env_key :global_multi_name_action
  @name_1 {__MODULE__, 1}
  @name_2 {__MODULE__, 2}
  @name_3 {__MODULE__, 3}
  @resolver {:my_module, :my_fun}

  setup do
    [pid_1, pid_2, dead_pid] = pids = for _index <- 1..3, do: spawn(&wait/0)
    kill(dead_pid)

    on_exit(fn ->
      Application.delete_env(:kernel, @env_key)

      for name <- [@name_1, @name_2, @name_3, {"abc", 1}, 1], do: :global.unregister_name(name)
      for pid <- pids, do: Process.exit(pid, :kill)
    end)

    [dead_pid: dead_pid, pid_1: pid_1, pid_2: pid_2]
  end

  defp assert_invalid_pid_error(fun_name, args) do
    assert_error FunctionClauseError,
                 build_function_clause_error_msg(":global.#{fun_name}/3", args),
                 {:global, fun_name, args}
  end

  defp assert_invalid_resolver_errors(fun_name, pid) do
    invalid_resolvers = [
      :abc,
      &Kernel.+/2,
      {:my_module},
      {:my_module, 1},
      {1, :my_fun},
      {:a, :b, :c}
    ]

    for resolver <- invalid_resolvers do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":global.allow_tuple_fun/1", [resolver]),
                   {:global, fun_name, [@name_1, pid, resolver]}
    end

    assert :global.whereis_name(@name_1) == :undefined
  end

  defp kill(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
  end

  defp trace(fun_name, args) do
    apply(:global, fun_name, args)
  rescue
    FunctionClauseError ->
      for {:global, name, arity_or_args, _location} <- __STACKTRACE__, do: {name, arity_or_args}
  end

  defp wait do
    receive do
      :stop -> :ok
    end
  end

  describe "re_register_name/3" do
    test "takes a fun with arity 3 as the resolver", %{pid_1: pid} do
      assert :global.re_register_name(@name_1, pid, &Map.put/3) == :yes
      assert :global.whereis_name(@name_1) == pid
    end

    test "raises FunctionClauseError if the second argument is not a PID" do
      assert_invalid_pid_error(:re_register_name, [@name_1, :abc, @resolver])
    end

    test "checks the PID before the resolver" do
      assert_invalid_pid_error(:re_register_name, [@name_1, :abc, :xyz])
    end

    test "raises FunctionClauseError if the resolver is not a fun with arity 3 or a pair of atoms",
         %{pid_1: pid} do
      assert_invalid_resolver_errors(:re_register_name, pid)
    end

    test "is in the trace once when the PID is invalid" do
      args = [@name_1, :abc, @resolver]
      assert trace(:re_register_name, args) == [re_register_name: args]
    end

    test "is in the trace under allow_tuple_fun/1 when the resolver is invalid", %{pid_1: pid} do
      assert trace(:re_register_name, [@name_1, pid, :abc]) ==
               [allow_tuple_fun: [:abc], re_register_name: 3]
    end

    test "free name", %{pid_1: pid} do
      assert :global.re_register_name(@name_1, pid, @resolver) == :yes
      assert :global.whereis_name(@name_1) == pid
    end

    test "takes the name from the process that has it", %{pid_1: pid_1, pid_2: pid_2} do
      :global.register_name(@name_1, pid_1, @resolver)

      assert :global.re_register_name(@name_1, pid_2, @resolver) == :yes
      assert :global.whereis_name(@name_1) == pid_2
    end

    test "gives a process a second name, without a log", %{pid_1: pid} do
      :global.register_name(@name_1, pid, @resolver)

      log =
        capture_log(fn ->
          assert :global.re_register_name(@name_2, pid, @resolver) == :yes
        end)

      assert :global.whereis_name(@name_1) == pid
      assert :global.whereis_name(@name_2) == pid
      refute log =~ "registered under several names"
    end

    test "dead process", %{dead_pid: dead_pid, pid_1: pid} do
      :global.register_name(@name_1, pid, @resolver)

      assert :global.re_register_name(@name_1, dead_pid, @resolver) == :yes
      assert :global.whereis_name(@name_1) == :undefined
    end
  end

  describe "register_name/3" do
    test "takes a fun with arity 3 as the resolver", %{pid_1: pid} do
      assert :global.register_name(@name_1, pid, &Map.put/3) == :yes
      assert :global.whereis_name(@name_1) == pid
    end

    test "raises FunctionClauseError if the second argument is not a PID" do
      assert_invalid_pid_error(:register_name, [@name_1, :abc, @resolver])
    end

    test "checks the PID before the resolver" do
      assert_invalid_pid_error(:register_name, [@name_1, :abc, :xyz])
    end

    test "raises FunctionClauseError if the resolver is not a fun with arity 3 or a pair of atoms",
         %{pid_1: pid} do
      assert_invalid_resolver_errors(:register_name, pid)
    end

    test "is in the trace once when the PID is invalid" do
      args = [@name_1, :abc, @resolver]
      assert trace(:register_name, args) == [register_name: args]
    end

    test "is in the trace under allow_tuple_fun/1 when the resolver is invalid", %{pid_1: pid} do
      assert trace(:register_name, [@name_1, pid, :abc]) ==
               [allow_tuple_fun: [:abc], register_name: 3]
    end

    test "free name", %{pid_1: pid} do
      assert :global.register_name(@name_1, pid, @resolver) == :yes
      assert :global.whereis_name(@name_1) == pid
    end

    test "name that isn't an atom", %{pid_1: pid} do
      assert :global.register_name({"abc", 1}, pid, @resolver) == :yes
      assert :global.whereis_name({"abc", 1}) == pid
    end

    test "name of another process", %{pid_1: pid_1, pid_2: pid_2} do
      :global.register_name(@name_1, pid_1, @resolver)

      log =
        capture_log(fn ->
          assert :global.register_name(@name_1, pid_2, @resolver) == :no
        end)

      assert :global.whereis_name(@name_1) == pid_1
      refute log =~ "registered under several names"
    end

    test "name the process has already", %{pid_1: pid} do
      :global.register_name(@name_1, pid, @resolver)

      log =
        capture_log(fn ->
          assert :global.register_name(@name_1, pid, @resolver) == :no
        end)

      assert :global.whereis_name(@name_1) == pid
      refute log =~ "registered under several names"
    end

    test "refuses a second name for a process, with a log of the new name and the ones it has",
         %{pid_1: pid} do
      :global.register_name(@name_1, pid, @resolver)
      :global.re_register_name(@name_2, pid, @resolver)

      log =
        capture_log(fn ->
          assert :global.register_name(@name_3, pid, @resolver) == :no
        end)

      assert :global.whereis_name(@name_3) == :undefined

      # Elixir's logger formats the terms with inspect/1.
      names = inspect([@name_3, @name_1, @name_2])

      assert log =~ "[error] global: #{inspect(pid)} registered under several names: #{names}\n"
    end

    test "gives a process a second name when global_multi_name_action is allow", %{pid_1: pid} do
      Application.put_env(:kernel, @env_key, :allow)
      :global.register_name(@name_1, pid, @resolver)

      log =
        capture_log(fn ->
          assert :global.register_name(@name_2, pid, @resolver) == :yes
        end)

      assert :global.whereis_name(@name_1) == pid
      assert :global.whereis_name(@name_2) == pid
      refute log =~ "registered under several names"
    end

    test "refuses a second name when global_multi_name_action has another value", %{pid_1: pid} do
      Application.put_env(:kernel, @env_key, :abc)
      :global.register_name(@name_1, pid, @resolver)

      log =
        capture_log(fn ->
          assert :global.register_name(@name_2, pid, @resolver) == :no
        end)

      assert :global.whereis_name(@name_2) == :undefined
      assert log =~ "registered under several names"
    end

    test "dead process", %{dead_pid: dead_pid} do
      assert :global.register_name(@name_1, dead_pid, @resolver) == :yes
      assert :global.whereis_name(@name_1) == :undefined
    end
  end

  describe "register_name_external/3" do
    test "free name", %{pid_1: pid} do
      assert :global.register_name_external(@name_1, pid, @resolver) == :yes
      assert :global.whereis_name(@name_1) == pid
    end

    test "name of another process", %{pid_1: pid_1, pid_2: pid_2} do
      :global.register_name(@name_1, pid_1, @resolver)

      assert :global.register_name_external(@name_1, pid_2, @resolver) == :no
      assert :global.whereis_name(@name_1) == pid_1
    end

    test "name the process has already", %{pid_1: pid} do
      :global.register_name_external(@name_1, pid, @resolver)

      assert :global.register_name_external(@name_1, pid, @resolver) == :no
      assert :global.whereis_name(@name_1) == pid
    end

    test "gives a process a second name, without a log", %{pid_1: pid} do
      :global.register_name(@name_1, pid, @resolver)

      log =
        capture_log(fn ->
          assert :global.register_name_external(@name_2, pid, @resolver) == :yes
        end)

      assert :global.whereis_name(@name_1) == pid
      assert :global.whereis_name(@name_2) == pid
      refute log =~ "registered under several names"
    end

    test "its name counts when register_name/3 looks for the names of a process", %{pid_1: pid} do
      :global.register_name_external(@name_1, pid, @resolver)

      log =
        capture_log(fn ->
          assert :global.register_name(@name_2, pid, @resolver) == :no
        end)

      assert :global.whereis_name(@name_2) == :undefined

      names = inspect([@name_2, @name_1])

      assert log =~ "[error] global: #{inspect(pid)} registered under several names: #{names}\n"
    end

    test "dead process", %{dead_pid: dead_pid} do
      assert :global.register_name_external(@name_1, dead_pid, @resolver) == :yes
      assert :global.whereis_name(@name_1) == :undefined
    end

    test "takes any term as the resolver", %{pid_1: pid} do
      assert :global.register_name_external(@name_1, pid, :abc) == :yes
      assert :global.whereis_name(@name_1) == pid
    end

    test "raises FunctionClauseError if the second argument is not a PID" do
      assert_invalid_pid_error(:register_name_external, [@name_1, :abc, @resolver])
    end
  end

  # Other processes of the node can have names too, so the tests look only at the names they register.
  describe "registered_names/0" do
    test "no names" do
      names = :global.registered_names()

      assert is_list(names)
      refute @name_1 in names
    end

    test "the names of all processes", %{pid_1: pid_1, pid_2: pid_2} do
      :global.register_name(@name_1, pid_1, @resolver)
      :global.register_name(@name_2, pid_2, @resolver)

      names = :global.registered_names()

      assert @name_1 in names
      assert @name_2 in names
    end
  end

  describe "unregister_name/1" do
    test "registered name", %{pid_1: pid} do
      :global.register_name(@name_1, pid, @resolver)

      assert :global.unregister_name(@name_1) == :ok
      assert :global.whereis_name(@name_1) == :undefined
      assert :global.register_name(@name_2, pid, @resolver) == :yes
    end

    test "name nobody has" do
      assert :global.unregister_name(@name_1) == :ok
    end
  end

  describe "whereis_name/1" do
    test "registered name", %{pid_1: pid} do
      :global.register_name(@name_1, pid, @resolver)

      assert :global.whereis_name(@name_1) == pid
    end

    test "name nobody has" do
      assert :global.whereis_name(@name_1) == :undefined
    end

    test "tells 1 from 1.0", %{pid_1: pid} do
      :global.register_name(1, pid, @resolver)

      assert :global.whereis_name(1) == pid
      assert :global.whereis_name(1.0) == :undefined
    end
  end
end
