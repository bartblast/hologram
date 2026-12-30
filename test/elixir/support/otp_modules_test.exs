defmodule Hologram.Test.OtpModulesTest do
  # Not async, since the pausable execution setting is global.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1, run_js: 4]
  import Hologram.Test.OtpModules

  alias Hologram.Compiler.CallGraph

  describe "reached_mfas/2" do
    test "gives the functions of Erlang modules, hand-ported ones included" do
      mfas = reached_mfas([{:queue, :peek, 1}])

      # The second one is hand-ported.
      assert {:queue, :peek, 1} in mfas
      assert {:erlang, :error, 2} in mfas

      refute {:queue, :join, 2} in mfas
    end

    test "gives the functions of the Elixir modules it's given" do
      mfa = {System, :untrap_signal, 2}

      refute mfa in reached_mfas([mfa])

      mfas = reached_mfas([mfa], elixir_modules: [System])

      assert mfa in mfas
      assert {:gen_event, :delete_handler, 3} in mfas

      # Called too, in a module that isn't given.
      refute Enum.any?(mfas, fn {module, _function, _arity} -> module == Enum end)
    end

    test "doesn't follow the Elixir code of a hand-ported function" do
      mfa = {Code, :ensure_compiled, 1}

      assert mfa in CallGraph.manually_ported_elixir_mfas()
      assert reached_mfas([mfa], elixir_modules: [Code]) == [mfa]
    end

    test "follows only the needed gated calls with the option for it" do
      gated = {:erl_features, :format_error, 2}
      opts = [gated_calls: :needed]

      assert gated in reached_mfas([{:io_lib, :write_atom, 1}])
      refute gated in reached_mfas([{:io_lib, :write_atom, 1}], opts)

      # It calls a guarded function in a way that can need the gated one.
      assert gated in reached_mfas([{:erl_lint, :module, 1}], opts)
    end
  end

  describe "reached_modules/2" do
    test "keeps only the functions the given functions reach" do
      queue =
        [{:queue, :peek, 1}]
        |> reached_modules()
        |> Enum.find(&(&1.module == :queue))

      kept = Enum.map(queue.functions, &{&1.name, &1.arity})

      assert {:peek, 1} in kept
      assert {:peek, 1} in queue.exports

      refute {:join, 2} in kept
      refute {:join, 2} in queue.exports
    end

    test "leaves out hand-ported functions" do
      modules = reached_modules([{:maps, :get, 2}])

      refute Enum.any?(modules, &(&1.module == :maps))
    end

    test "leaves out Elixir modules, except the ones it's given" do
      mfas = [{System, :untrap_signal, 2}]

      modules_without_opts = reached_modules(mfas)
      refute Enum.any?(modules_without_opts, &(&1.module == System))

      modules = reached_modules(mfas, elixir_modules: [System])
      system = Enum.find(modules, &(&1.module == System))
      kept = Enum.map(system.functions, &{&1.name, &1.arity})

      assert {:untrap_signal, 2} in kept
      assert {:untrap_signal, 2} in system.exports

      refute {:trap_signal, 3} in kept
      refute {:trap_signal, 3} in system.exports

      refute Enum.any?(modules, &(&1.module == Enum))
    end

    test "leaves out hand-ported functions of an Elixir module" do
      assert reached_modules([{Code, :ensure_compiled, 1}], elixir_modules: [Code]) == []
    end

    @tag :tmp_dir
    test "a run fails when it calls a function that isn't reached", %{tmp_dir: tmp_dir} do
      binary =
        compile_erlang("""
        -module(otp_modules_test).
        -export([reached/0, not_reached/0]).
        reached() -> queue:peek(queue:new()).
        not_reached() -> queue:len(queue:new()).
        """)

      other_modules = reached_modules([{:queue, :new, 0}, {:queue, :peek, 1}])

      assert run_js(binary, [reached: [], not_reached: []], tmp_dir, other_modules: other_modules) ==
               [ok: :empty, missing: {:queue, :len, 1}]
    end

    test "raises when pausable execution is off" do
      on_exit(fn -> Application.delete_env(:hologram, :pausable_execution) end)
      Application.put_env(:hologram, :pausable_execution, false)

      assert_raise ArgumentError, "pausable execution is off", fn ->
        reached_modules([{:queue, :peek, 1}])
      end
    end
  end
end
