defmodule HologramFeatureTests.JavaScriptInterop.JSErrorsPage do
  use Hologram.Page
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  js_import :api, from: "./failing_api.mjs"
  js_import :spinner, from: "./failing_api.mjs"

  route "/js-interop/js-errors"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="after_rejection"> After rejection </button>
      <button $click="after_throw"> After throw </button>
      <button $click="call_on_missing_element"> Call on missing element </button>
      <button $click="catch_rejection"> Catch rejection </button>
      <button $click="catch_throw"> Catch throw </button>
      <button $click="load_user"> Load user </button>
      <button $click="read_code"> Read code </button>
      <button $click="read_spinner"> Read spinner </button>
      <button $click="reraise_rejection"> Reraise rejection </button>
      <button $click="reraise_throw"> Reraise throw </button>
      <button $click="rescue_rejection"> Rescue rejection </button>
      <button $click="rescue_throw"> Rescue throw </button>
      <button $click="string_rejection"> String rejection </button>
      <button $click="string_throw"> String throw </button>
      <button $click="throw_in_promise"> Throw in promise </button>
      <button $click="throw_in_timer"> Throw in timer </button>
      <button $click="undefined_rejection"> Undefined rejection </button>
      <button $click="undefined_throw"> Undefined throw </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:after_rejection, _params, component) do
    user = fetch_user()
    put_state(component, :result, user)
  after
    JS.call(:spinner, :hide, [])
  end

  def action(:after_throw, _params, component) do
    user = read_user()
    put_state(component, :result, user)
  after
    JS.call(:spinner, :hide, [])
  end

  # focus is also the name of a global function, which must not be called instead.
  def action(:call_on_missing_element, _params, component) do
    result =
      :document
      |> JS.call(:querySelector, ["#missing"])
      |> JS.call(:focus, [])

    put_state(component, :result, result)
  rescue
    error in Hologram.JSError ->
      put_state(component, :result, {:rescued, error.name, error.message})
  end

  def action(:catch_rejection, _params, component) do
    put_state(component, :result, fetch_user())
  catch
    :error, error -> put_state(component, :result, {:caught, error.name, error.message})
  end

  def action(:catch_throw, _params, component) do
    put_state(component, :result, read_user())
  catch
    :error, error -> put_state(component, :result, {:caught, error.name, error.message})
  end

  # The example of the issue this was fixed in (#3169)
  def action(:load_user, _params, component) do
    user =
      :api
      |> JS.call(:fetchUser, [1])
      |> Task.await()

    put_state(component, :result, user)
  rescue
    _error -> put_state(component, :result, "Couldn't load the user")
  after
    JS.call(:spinner, :hide, [])
  end

  def action(:read_code, _params, component) do
    put_state(component, :result, read_user())
  rescue
    error in Hologram.JSError ->
      put_state(component, :result, {:code, JS.get(error.value, :code)})
  end

  def action(:read_spinner, _params, component) do
    put_state(component, :result, {:spinner_visible, JS.get(:spinner, :visible)})
  end

  def action(:reraise_rejection, _params, component) do
    put_state(component, :result, fetch_user())
  rescue
    error in Hologram.JSError -> reraise error, __STACKTRACE__
  end

  def action(:reraise_throw, _params, component) do
    put_state(component, :result, read_user())
  rescue
    error in Hologram.JSError -> reraise error, __STACKTRACE__
  end

  def action(:rescue_rejection, _params, component) do
    put_state(component, :result, fetch_user())
  rescue
    error in Hologram.JSError -> put_state(component, :result, rescued(error))
  end

  def action(:rescue_throw, _params, component) do
    put_state(component, :result, read_user())
  rescue
    error in Hologram.JSError -> put_state(component, :result, rescued(error))
  end

  def action(:string_rejection, _params, component) do
    result =
      :api
      |> JS.call(:rejectWith, ["my reason"])
      |> Task.await()

    put_state(component, :result, result)
  rescue
    error in Hologram.JSError -> put_state(component, :result, {:rejected, error})
  end

  def action(:string_throw, _params, component) do
    put_state(component, :result, JS.call(:api, :throwValue, ["my reason"]))
  rescue
    error in Hologram.JSError -> put_state(component, :result, {:thrown, error})
  end

  def action(:throw_in_promise, _params, component) do
    JS.call(:api, :callInPromise, [fn -> {:read, read_user()} end])

    component
  end

  def action(:throw_in_timer, _params, component) do
    JS.call(:setTimeout, [fn -> {:read, read_user()} end, 0])

    component
  end

  # Called without a value, so JS rejects with undefined.
  def action(:undefined_rejection, _params, component) do
    result =
      :api
      |> JS.call(:rejectWith, [])
      |> Task.await()

    put_state(component, :result, result)
  rescue
    error in Hologram.JSError -> put_state(component, :result, {:rejected, error})
  end

  # Called without a value, so JS throws undefined.
  def action(:undefined_throw, _params, component) do
    put_state(component, :result, JS.call(:api, :throwValue, []))
  rescue
    error in Hologram.JSError -> put_state(component, :result, {:thrown, error})
  end

  # The calls below aren't tail calls, so these functions are in the stacktrace.

  defp fetch_user do
    user =
      :api
      |> JS.call(:fetchUser, [1])
      |> Task.await()

    {:ok, user}
  end

  defp read_user do
    {:ok, JS.call(:api, :readUser, [1])}
  end

  defp rescued(error) do
    {:rescued, error.name, error.message, Exception.message(error)}
  end
end
