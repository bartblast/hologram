defmodule Hologram.Test.OtpModulesTest do
  # Not async, since the pausable execution setting is global.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1, run_js: 4]
  import Hologram.Test.OtpModules

  setup do
    on_exit(fn -> Application.delete_env(:hologram, :pausable_execution) end)
    Application.put_env(:hologram, :pausable_execution, true)
  end

  test "reached_mfas/1" do
    mfas = reached_mfas([{:queue, :peek, 1}])

    # The second one is hand-ported.
    assert {:queue, :peek, 1} in mfas
    assert {:erlang, :error, 2} in mfas

    refute {:queue, :join, 2} in mfas
  end

  describe "reached_modules/1" do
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
      Application.put_env(:hologram, :pausable_execution, false)

      assert_raise ArgumentError, "pausable execution is off", fn ->
        reached_modules([{:queue, :peek, 1}])
      end
    end
  end
end
