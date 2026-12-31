defmodule HologramFeatureTests.ErrorCodePage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.ErrorCodeFixture

  # raise_own_message/0 always raises, so the action that calls it doesn't return.
  @dialyzer {:nowarn_function, action: 3}
  @dialyzer {:no_return, raise_own_message: 0}

  route "/error-code"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="bad_argument"> Bad argument </button>
      <button $click="no_error"> No error </button>
      <button $click="own_message"> Own message </button>
      <button $click="rescued_bad_argument"> Rescued bad argument </button>
      <button $click="rescued_own_message"> Rescued own message </button>
    </p>
    <pre id="result">{inspect(@result)}</pre>
    """
  end

  def action(:bad_argument, _params, component) do
    put_state(component, :result, byte_size(wrap_term(:not_a_bitstring)))
  end

  def action(:no_error, _params, component) do
    put_state(component, :result, :no_error)
  end

  def action(:own_message, _params, component) do
    raise_own_message()
    component
  end

  def action(:rescued_bad_argument, _params, component) do
    result =
      try do
        byte_size(wrap_term(:not_a_bitstring))
      rescue
        error in ArgumentError -> {:rescued, Exception.message(error)}
      end

    put_state(component, :result, result)
  end

  def action(:rescued_own_message, _params, component) do
    result =
      try do
        raise_own_message()
      rescue
        error in ErrorCodeFixture -> {:rescued, Exception.message(error)}
      end

    put_state(component, :result, result)
  end

  defp raise_own_message, do: raise(ErrorCodeFixture, code: 7)
end
