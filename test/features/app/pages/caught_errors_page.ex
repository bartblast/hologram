defmodule HologramFeatureTests.CaughtErrorsPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.CompiledElixirFixture

  # raise_error/1 always raises, so what leads to it doesn't return, unless it rescues the error.
  @dialyzer {:nowarn_function, action: 3}
  @dialyzer {:no_return, raise_error: 1}

  route "/caught-errors"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="compiled_no_matching_clause"> Compiled no matching clause </button>
      <button $click="listener"> Listener </button>
      <button $click="no_matching_clause"> No matching clause </button>
      <button $click="rescued"> Rescued </button>
      <button $click="reraised"> Reraised </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Every call leading to a raise is non-tail, or the BEAM's last-call optimization would drop the
  # caller's frame from the trace.

  def action(:compiled_no_matching_clause, _params, component) do
    result = CompiledElixirFixture.rescue_argument_error(fn -> raise_error("compiled") end)

    put_state(component, :result, result)
  end

  # The browser takes the error the listener raises, and the code that dispatches the event goes on.
  def action(:listener, _params, component) do
    result =
      try do
        target = JS.new(:EventTarget, [])

        JS.call(target, :addEventListener, [
          "test:raise",
          fn _event -> {:called, raise_error("listener")} end
        ])

        {:dispatched, JS.dispatch_event(target, "test:raise")}
      rescue
        error -> {:rescued, error}
      end

    put_state(component, :result, result)
  end

  def action(:no_matching_clause, _params, component) do
    result =
      try do
        {:called, raise_error("unmatched")}
      rescue
        error in ArgumentError -> {:rescued, error}
      end

    put_state(component, :result, result)
  end

  def action(:rescued, _params, component) do
    result =
      try do
        {:called, raise_error("rescued")}
      rescue
        error -> {Exception.message(error), __STACKTRACE__}
      end

    put_state(component, :result, result)
  end

  def action(:reraised, _params, _component) do
    {:called, raise_error("reraised")}
  rescue
    error -> reraise error, __STACKTRACE__
  end

  defp raise_error(message), do: {:raised, raise(message)}
end
