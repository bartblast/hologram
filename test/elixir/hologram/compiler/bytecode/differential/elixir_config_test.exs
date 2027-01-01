defmodule Hologram.Compiler.Bytecode.Differential.ElixirConfigTest do
  # Not async: a test boots a VM of its own, which can time out while other tests load the machine.
  use Hologram.Test.BasicCase, async: false
  import Hologram.Test.Differential

  alias Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # Its other exports write to the running compiler's config server.
  test ":elixir_config", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam_in_modes(:elixir_config, tmp_dir, [[], [pausable: :listed]],
      only: [identifier_tokenizer: 0]
    )
  end

  # The client writes the settings out by hand, so this fails when a version of Elixir adds one or
  # changes its default. Mix changes some of them in this VM, so they come from an Erlang node that
  # starts only Elixir.
  #
  # The boot (45 seconds), the two calls (30 each) and the JS run (30) can take up to 135 seconds,
  # more than the default 60 a test has.
  @tag timeout: 180_000
  test "the client has the settings of :elixir_config", %{tmp_dir: tmp_dir} do
    elixir_ebin = Application.app_dir(:elixir, "ebin")

    all_settings =
      with_peer([args: [~c"-pa", String.to_charlist(elixir_ebin)]], fn call ->
        {:ok, _apps} = call.(:application, :ensure_all_started, [:elixir])
        call.(:ets, :tab2list, [:elixir_config])
      end)

    # Some versions of Elixir 1.19 have initial_dbg_callback, which only Mix's compiler reads.
    settings = List.keydelete(all_settings, :initial_dbg_callback, 0)

    assert {{:uri, "https"}, 443} in settings

    calls = for {key, _value} <- settings, do: {:get, [key]}
    {:elixir_config, binary, _path} = :code.get_object_code(:elixir_config)
    results = BytecodeRunner.run_js(binary, calls, tmp_dir)

    client_settings =
      Enum.zip_with(settings, results, fn {key, _value}, result -> {key, result} end)

    assert client_settings == for({key, value} <- settings, do: {key, {:ok, value}})
  end
end
