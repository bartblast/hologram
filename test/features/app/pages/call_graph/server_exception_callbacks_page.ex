# The scenarios on this page verify that the exception/1 and blame/2 of an exception only server code
# names reach the browser: init/3 puts one fixture's module and structs of other exceptions into the
# state. Client-reachable code on this page (template, actions) must not name any of them, otherwise
# the scenarios silently stop testing that.
defmodule HologramFeatureTests.CallGraph.ServerExceptionCallbacksPage do
  use Hologram.Page

  alias HologramFeatureTests.ExceptionBlameFixture
  alias HologramFeatureTests.ExceptionCallbackFixture

  route "/call-graph/server-exception-callbacks"

  layout HologramFeatureTests.Components.DefaultLayout

  state :custom_error, :any
  state :error_module, :any
  state :key_error, :any
  state :result, :any
  state :undefined_function_error, :any

  def init(_params, component, _server) do
    put_state(component,
      custom_error: %ExceptionBlameFixture{message: "from init"},
      error_module: ExceptionCallbackFixture,
      key_error: %KeyError{key: :nmae, term: %{name: 1}},
      result: nil,
      undefined_function_error: %UndefinedFunctionError{
        module: HologramFeatureTests.MissingModule,
        function: :run,
        arity: 0
      }
    )
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="raise_module"> Raise module </button>
      <button $click={:blame, error: @custom_error}> Blame custom error </button>
      <button $click={:blame, error: @key_error}> Blame key error </button>
      <button $click={:blame, error: @undefined_function_error}> Blame undefined function error </button>
    </p>
    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:blame, params, component) do
    {blamed, _stacktrace} = Exception.blame(:error, params.error, [])

    put_state(component, :result, Exception.message(blamed))
  end

  def action(:raise_module, _params, component) do
    result =
      try do
        raise component.state.error_module, 10
      rescue
        error -> Exception.message(error)
      end

    put_state(component, :result, result)
  end
end
