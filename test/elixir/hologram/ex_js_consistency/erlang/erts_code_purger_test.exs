defmodule Hologram.ExJsConsistency.Erlang.ErtsCodePurgerTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erts_code_purger_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1]

  @moduletag :consistency

  @module :erts_code_purger_test_module

  defp load_module do
    binary =
      compile_erlang("""
      -module(#{@module}).
      -export([wait/0]).
      wait() -> receive stop -> ok end.
      """)

    {:module, @module} = :erlang.load_module(@module, binary)
  end

  # Returns a process that waits in the current code of the module.
  defp spawn_waiting do
    pid = spawn(@module, :wait, [])
    wait_until(fn -> Process.info(pid, :status) == {:status, :waiting} end)

    pid
  end

  setup do
    on_exit(fn ->
      :code.purge(@module)
      :code.delete(@module)
      :code.purge(@module)
    end)
  end

  describe "finish_after_on_load/2" do
    # The client-only tests have no counterpart here:
    # "raises ArgumentError for a module that isn't being loaded, or an argument of another type"

    # Starts loading a version of the module that has an on_load function.
    defp load_pending do
      binary =
        compile_erlang("""
        -module(#{@module}).
        -on_load(init/0).
        init() -> ok.
        """)

      prepared_code = :erlang.prepare_loading(@module, binary)
      {:on_load, [@module]} = :erlang.finish_loading([prepared_code])
      :ok = :erlang.call_on_load_function(@module)
    end

    test "makes the module current when the function gave ok" do
      load_pending()

      assert :erts_code_purger.finish_after_on_load(@module, true) == :ok
      assert :erlang.module_loaded(@module)
    end

    test "drops the module's new version when the function failed" do
      load_pending()

      assert :erts_code_purger.finish_after_on_load(@module, false) == :ok
      refute :erlang.module_loaded(@module)
    end
  end

  describe "purge/1" do
    test "module that was never loaded" do
      assert :erts_code_purger.purge(:erts_code_purger_test_never_loaded) == {false, false}
    end

    test "module without old code" do
      load_module()

      assert :erts_code_purger.purge(@module) == {false, false}
      assert :erlang.module_loaded(@module)
    end

    test "module with old code that no process runs" do
      load_module()
      :erlang.delete_module(@module)

      assert :erts_code_purger.purge(@module) == {true, false}
      assert :erts_code_purger.purge(@module) == {false, false}
    end

    test "kills a process that waits in the old code" do
      load_module()
      pid = spawn_waiting()
      ref = Process.monitor(pid)
      load_module()

      assert :erts_code_purger.purge(@module) == {true, true}

      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
      refute :erlang.check_old_code(@module)
    end

    test "leaves a process that waits in the current code" do
      load_module()
      load_module()
      pid = spawn_waiting()

      assert :erts_code_purger.purge(@module) == {true, false}

      assert Process.alive?(pid)
    end

    test "raises FunctionClauseError if the argument is not an atom" do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":erts_code_purger.purge/1", [1]),
                   {:erts_code_purger, :purge, [1]}
    end
  end

  describe "soft_purge/1" do
    # The client-only test has no counterpart here:
    # "raises ArgumentError if the argument is not an atom"

    test "module that was never loaded" do
      assert :erts_code_purger.soft_purge(:erts_code_purger_test_never_loaded) == true
    end

    test "module with old code that no process runs" do
      load_module()
      :erlang.delete_module(@module)

      assert :erts_code_purger.soft_purge(@module) == true
      refute :erlang.check_old_code(@module)
    end

    test "keeps old code that a process waits in, and the process" do
      load_module()
      pid = spawn_waiting()
      :erlang.delete_module(@module)

      assert :erts_code_purger.soft_purge(@module) == false

      assert :erlang.check_old_code(@module)
      assert Process.alive?(pid)
    end
  end
end
