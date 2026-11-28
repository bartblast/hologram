# The scenarios on this page verify that the functions the runtime calls on an exception, its
# message/1, exception/1 and blame/2, ship with its type for an exception only server code names:
# init/3 puts the exception fixtures, or the module of one, into the state. Client-reachable code
# on this page (template, actions) must not name the exception fixtures, otherwise the scenarios
# silently stop testing that.
defmodule HologramFeatureTests.CallGraph.ServerExceptionsPage do
  use Hologram.Page

  alias HologramFeatureTests.ExceptionBlameFixture
  alias HologramFeatureTests.ExceptionMessageFixture
  alias HologramFeatureTests.ExceptionModuleFixture

  route "/call-graph/server-exceptions"

  layout HologramFeatureTests.Components.DefaultLayout

  def init(_params, component, _server) do
    put_state(component,
      blamed: nil,
      blamed_error: %ExceptionBlameFixture{},
      error: %ExceptionMessageFixture{code: "from init"},
      error_module: ExceptionModuleFixture,
      raised: nil,
      shown: false
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="blame"> Blame </button>
      <button $click="raise"> Raise </button>
      <button $click="show"> Show </button>
    </p>
    <p>
      Blamed: <strong id="blamed">{@blamed}</strong>
    </p>
    <p>
      Message: <strong id="message">{%if @shown}{Exception.message(@error)}{/if}</strong>
    </p>
    <p>
      Raised: <strong id="raised">{@raised}</strong>
    </p>
    """
  end

  def action(:blame, _params, component) do
    {blamed_error, _stacktrace} = Exception.blame(:error, component.state.blamed_error, [])

    put_state(component, :blamed, Exception.message(blamed_error))
  end

  def action(:raise, _params, component) do
    message =
      try do
        raise component.state.error_module, "raised in an action"
      rescue
        error -> Exception.message(error)
      end

    put_state(component, :raised, message)
  end

  def action(:show, _params, component) do
    put_state(component, :shown, true)
  end
end
