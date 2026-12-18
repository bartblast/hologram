defmodule HologramFeatureTests.CompiledErlangPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/compiled-erlang"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="run_app_module"> Run app module </button>
      <button $click="run_otp_module"> Run OTP module </button>
      <button $click="run_elixir_aliases"> Run elixir_aliases </button>
      <button $click="run_elixir_config"> Run elixir_config </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:run_app_module, _params, component) do
    put_state(component, :result, :compiled_fixture.run([1, 2, 3]))
  end

  # :queue has no hand-written JavaScript port, so its functions are compiled.
  def action(:run_otp_module, _params, component) do
    queue = :queue.in(3, :queue.in(2, :queue.in(1, :queue.new())))

    put_state(component, :result, :queue.to_list(queue))
  end

  # Module.concat/1 and Module.safe_concat/1 call :elixir_aliases, which has no hand-written port.
  def action(:run_elixir_aliases, _params, component) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    result = {Module.concat([Foo, "Bar"]), Module.safe_concat([String, "Tokenizer"])}

    put_state(component, :result, result)
  end

  # Macro.classify_atom/1 calls :elixir_config.identifier_tokenizer/0, which has no hand-written port.
  def action(:run_elixir_config, _params, component) do
    put_state(component, :result, Macro.classify_atom(:foo))
  end
end
