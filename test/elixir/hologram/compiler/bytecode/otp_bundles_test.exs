defmodule Hologram.Compiler.Bytecode.OtpBundlesTest do
  # OTP code that uses kernel processes, run on nothing but the functions the call graph finds for it.
  # Not async, since the pausable execution setting is global.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner, only: [compile_erlang: 1, run_js: 4]
  import Hologram.Test.OtpModules

  @moduletag :tmp_dir

  setup do
    on_exit(fn -> Application.delete_env(:hologram, :pausable_execution) end)
    Application.put_env(:hologram, :pausable_execution, true)
  end

  # Runs f/0 of the module, which calls the given functions.
  defp run_js_on_reached(source, mfas, tmp_dir) do
    source
    |> compile_erlang()
    |> run_js([f: []], tmp_dir, other_modules: reached_modules(mfas), pausable: :all)
  end

  # The expected result is written out, since the BEAM's own kernel_sup is another process.
  test "net_kernel:stop/0 without distribution", %{tmp_dir: tmp_dir} do
    source = """
    -module(otp_bundles_test_stop).
    -export([f/0]).
    f() -> {net_kernel:stop(), net_kernel:stop()}.
    """

    not_found = {:error, :not_found}

    assert run_js_on_reached(source, [{:net_kernel, :stop, 0}], tmp_dir) ==
             [ok: {not_found, not_found}]
  end

  # sys calls back into gen_server for these, on a module it's given.
  test "system messages to kernel_sup", %{tmp_dir: tmp_dir} do
    source = """
    -module(otp_bundles_test_system).
    -export([f/0]).
    f() ->
      Pid = whereis(kernel_sup),
      State = sys:get_state(kernel_sup, infinity),
      State = sys:replace_state(kernel_sup, fun(S) -> S end, infinity),
      Children = supervisor:which_children(kernel_sup),
      Stopped = gen_server:stop(kernel_sup),
      {element(1, State), Children, Stopped, whereis(kernel_sup) =:= Pid}.
    """

    mfas = [
      {:gen_server, :stop, 1},
      {:hologram_kernel, :start, 1},
      {:supervisor, :which_children, 1},
      {:sys, :get_state, 2},
      {:sys, :replace_state, 3}
    ]

    assert run_js_on_reached(source, mfas, tmp_dir) == [ok: {:state, [], :ok, false}]
  end

  # A run has every port, so it doesn't show whether these are reached.
  test "the ports kernel_sup needs are reached from the code that names it" do
    ports = [
      {:erlang, :process_info, 2},
      {:erts_internal, :garbage_collect, 1},
      {:logger, :log_allowed, 4}
    ]

    assert ports -- reached_mfas([{:net_kernel, :stop, 0}]) == []
  end
end
