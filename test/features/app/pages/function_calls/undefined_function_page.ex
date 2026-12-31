defmodule HologramFeatureTests.FunctionCalls.UndefinedFunctionPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.ErrorHandlerFixture
  alias HologramFeatureTests.ModuleFixture1
  alias HologramFeatureTests.NonexistentModule
  alias HologramFeatureTests.UndefinedFunctionFixture

  @compile {:no_warn_undefined, [ModuleFixture1, NonexistentModule, UndefinedFunctionFixture]}

  # Every action but one calls a function that doesn't exist.
  @dialyzer {:nowarn_function, action: 3}

  route "/function-calls/undefined-function"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # A button is clicked by a label the browser driver matches as a substring, so no label here may
  # contain another's.
  def template do
    ~HOLO"""
    <p>
      <button $click="direct_call"> Direct call </button>
      <button $click={:apply_call, args: [1, 2]}> Call through apply </button>
      <button $click="capture"> Capture </button>
      <button $click="private_function"> Private function </button>
      <button $click="local_private_function"> Local call of a private one </button>
      <button $click="waiting_handler"> Waiting handler </button>
      <button $click="no_handler"> No handler </button>
      <button $click="process_missing_function"> Process, missing function </button>
      <button $click="process_missing_module"> Process, missing module </button>
      <button $click="process_waiting_handler"> Process, handler that waits </button>
      <button $click="process_waiting_missing_module"> Process, waiting for a missing one </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # The arguments come from the event, as the Elixir compiler makes a plain call out of an apply/3 whose
  # arguments it knows.
  def action(:apply_call, params, component) do
    result = apply(UndefinedFunctionFixture, :missing, params.args)

    put_state(component, :result, result)
  end

  def action(:capture, _params, component) do
    fun = &UndefinedFunctionFixture.missing/1

    put_state(component, :result, Enum.map([1, 2], fun))
  end

  def action(:direct_call, _params, component) do
    put_state(component, :result, UndefinedFunctionFixture.missing(1))
  end

  def action(:local_private_function, _params, component) do
    put_state(component, :result, UndefinedFunctionFixture.call_private(1))
  end

  # The call of public_fun/2 puts the module on the page, or the message would say that it isn't
  # available.
  def action(:no_handler, _params, component) do
    message =
      try do
        ModuleFixture1.missing(1)
      rescue
        error in UndefinedFunctionError -> Exception.message(error)
      end

    put_state(component, :result, {ModuleFixture1.public_fun(1, 2), message})
  end

  def action(:private_function, _params, component) do
    put_state(component, :result, UndefinedFunctionFixture.private_fun(1))
  end

  def action(:process_missing_function, _params, component) do
    result = run_with_error_handler(fn -> ModuleFixture1.missing(1) end)

    put_state(component, :result, result)
  end

  def action(:process_missing_module, _params, component) do
    result = run_with_error_handler(fn -> NonexistentModule.missing(1) end)

    put_state(component, :result, result)
  end

  def action(:process_waiting_handler, _params, component) do
    result = run_with_error_handler(fn -> ModuleFixture1.missing_waiting(1) end)

    put_state(component, :result, result)
  end

  def action(:process_waiting_missing_module, _params, component) do
    result = run_with_error_handler(fn -> NonexistentModule.missing_waiting(1) end)

    put_state(component, :result, result)
  end

  def action(:waiting_handler, _params, component) do
    put_state(component, :result, UndefinedFunctionFixture.missing_waiting(1))
  end

  # Runs the function in a process of its own, which has the error handler set, and returns its result.
  defp run_with_error_handler(fun) do
    owner = self()

    spawn(fn ->
      Process.flag(:error_handler, ErrorHandlerFixture)
      send(owner, {:result, fun.()})
    end)

    receive do
      {:result, result} -> result
    end
  end
end
