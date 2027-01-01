defmodule HologramFeatureTests.JavaScriptInterop.AsyncPage do
  use Hologram.Page
  use Hologram.DB
  use Hologram.JS

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.Components.JavaScriptInterop.StoredFunctionComponent
  alias HologramFeatureTests.ModuleFixture3

  # :erlang.andalso/2 and :erlang.orelse/2 are short-circuit operators rather than exported
  # functions, so calling them by name trips the undefined-function check even though they
  # compile.
  @compile {:no_warn_undefined, [{:erlang, :andalso, 2}, {:erlang, :orelse, 2}]}

  js_import from: "./helpers.mjs", as: :helpers
  js_import :AsyncCounter, from: "./helpers.mjs"
  js_import :promiseValue, from: "./helpers.mjs"

  route "/js-interop/async"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any
  state :stored_fun, :any

  def init(_params, component, _server) do
    put_state(component, result: nil, stored_fun: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="async_andalso"> Async andalso </button>
    </p>
    <p>
      <button $click="async_anonymous_function_call"> Async anonymous function call </button>
    </p>
    <p>
      <button $click="async_apply"> Async apply </button>
    </p>
    <p>
      <button $click="async_case"> Async case </button>
    </p>
    <p>
      <button $click="async_comprehension"> Async comprehension </button>
    </p>
    <p>
      <button $click="async_cond"> Async cond </button>
    </p>
    <p>
      <button $click="async_dynamic_call"> Async dynamic call </button>
    </p>
    <p>
      <button $click="async_eval"> Async eval </button>
    </p>
    <p>
      <button $click="async_exec"> Async exec </button>
    </p>
    <p>
      <button $click="async_get"> Async get </button>
    </p>
    <p>
      <button $click="async_new"> Async new </button>
    </p>
    <p>
      <button $click="async_compiled_erlang"> Async compiled Erlang </button>
    </p>
    <p>
      <button $click="async_compiled_erlang_fun"> Async fun made in compiled Erlang </button>
    </p>
    <p>
      <button $click="async_orelse"> Async orelse </button>
    </p>
    <p>
      <button $click="async_with"> Async with </button>
    </p>
    <p>
      <button $click="call_async_method"> Call async method </button>
    </p>
    <p>
      <button $click="call_promise_method"> Call promise method </button>
    </p>
    <p>
      <button $click={:await_apply, args: [20, 22]}> Await apply </button>
    </p>
    <p>
      <button $click={:await_module_in_variable, module: __MODULE__}> Await module in variable </button>
    </p>
    <p>
      <button $click={:await_module_in_private_function, module: __MODULE__}> Await module in private function </button>
    </p>
    <p>
      <button $click="await_stored_task_fun"> Await stored task fun </button>
    </p>
    <p>
      <button $click="callback_enum_filter"> Callback Enum.filter </button>
    </p>
    <p>
      <button $click="callback_enum_map_capture"> Callback Enum.map capture </button>
    </p>
    <p>
      <button $click="callback_enum_map_fn"> Callback Enum.map fn </button>
    </p>
    <p>
      <button $click="callback_enum_map_long_list"> Callback Enum.map long list </button>
    </p>
    <p>
      <button $click="callback_enum_map_over_map"> Callback Enum.map over map </button>
    </p>
    <p>
      <button $click="callback_compiled_erlang_apply"> Callback compiled Erlang apply </button>
    </p>
    <p>
      <button $click="callback_compiled_erlang_fun_last"> Callback compiled Erlang fun last </button>
    </p>
    <p>
      <button $click="callback_compiled_erlang_lambda"> Callback compiled Erlang lambda </button>
    </p>
    <p>
      <button $click="callback_compiled_erlang_local"> Callback compiled Erlang local </button>
    </p>
    <p>
      <button $click="callback_compiled_binary_replace"> Callback compiled binary replace </button>
    </p>
    <p>
      <button $click="callback_compiled_maps_fold"> Callback compiled maps fold </button>
    </p>
    <p>
      <button $click="callback_compiled_erlang_remote"> Callback compiled Erlang remote </button>
    </p>
    <p>
      <button $click="callback_db_transaction"> Callback DB.transaction </button>
    </p>
    <p>
      <button $click="callback_enum_reduce"> Callback Enum.reduce </button>
    </p>
    <p>
      <button $click="callback_enum_sort_by"> Callback Enum.sort_by </button>
    </p>
    <p>
      <button $click="callback_js_in_waiting_action"> Callback JS in waiting action </button>
    </p>
    <p>
      <button $click="callback_nested"> Callback nested </button>
    </p>
    <p>
      <button $click="callback_own_function"> Callback own function </button>
    </p>
    <p>
      <button $click="callback_task_await_capture"> Callback Task.await capture </button>
    </p>
    <p>
      <button $click="callback_uri_encode"> Callback URI.encode </button>
    </p>
    <p>
      <button $click="callback_warn_once"> Callback IO.warn_once </button>
    </p>
    <p>
      <button $click="store_task_fun"> Store task fun </button>
    </p>
    <p>
      <button $click="store_waiting_fun"> Store waiting fun </button>
    </p>
    <StoredFunctionComponent cid="stored_function" fun={@stored_fun} />
    <p>
      Call result: <strong id="call_result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # The operator is written out as a call, since `and` in a function body compiles to a case.
  def action(:async_andalso, _params, component) do
    sum =
      :helpers
      |> JS.call(:asyncSum, [20, 22])
      |> Task.await()

    result = :erlang.andalso(sum == 42, :andalso_right)

    put_state(component, :result, result)
  end

  def action(:async_anonymous_function_call, _params, component) do
    fun = fn x, y ->
      :helpers
      |> JS.call(:asyncSum, [x, y])
      |> Task.await()
    end

    result = fun.(13, 14)

    put_state(component, :result, {result, is_integer(result)})
  end

  def action(:async_apply, _params, component) do
    result =
      :helpers
      |> JS.call(:asyncSum, [15, 16])
      |> Task.await()

    # apply/3 is the construct under test
    # credo:disable-for-next-line Credo.Check.Refactor.Apply
    is_int = apply(Kernel, :is_integer, [result])

    put_state(component, :result, {result, is_int})
  end

  # The arguments come from the event, as the Elixir compiler makes a plain call out of an apply/3 whose
  # arguments it knows.
  def action(:await_apply, params, component) do
    result = apply(__MODULE__, :awaited_sum, params.args)

    put_state(component, :result, {result, is_integer(result)})
  end

  def action(:await_module_in_private_function, params, component) do
    # Explicit call to have Hologram include load/0 in the bundle.
    # TODO: replace with MFA whitelisting once it's supported in Hologram.
    load()

    put_state(component, :result, load_through(params.module))
  end

  # The module comes from the event, as the Elixir compiler makes a plain call out of one whose module
  # it knows.
  def action(:await_module_in_variable, params, component) do
    module = params.module
    result = module.awaited_sum(19, 23)

    put_state(component, :result, {result, is_integer(result)})
  end

  # The stored function hands its task over, so the action, which awaits, does the waiting.
  def action(:await_stored_task_fun, _params, component) do
    result = Task.await(component.state.stored_fun.())

    put_state(component, :result, {result, is_integer(result)})
  end

  def action(:async_case, _params, component) do
    result =
      :helpers
      |> JS.call(:asyncSum, [12, 23])
      |> Task.await()

    label =
      case result do
        36 -> :wrong
        35 -> :matched
        _fallback -> :unknown
      end

    put_state(component, :result, label)
  end

  def action(:async_comprehension, _params, component) do
    multiplier =
      :helpers
      |> JS.call(:asyncSum, [1, 2])
      |> Task.await()

    result = for x <- [10, 20, 30], do: x * multiplier

    put_state(component, :result, result)
  end

  def action(:async_cond, _params, component) do
    result =
      :helpers
      |> JS.call(:asyncSum, [15, 25])
      |> Task.await()

    label =
      cond do
        result == 41 -> :wrong
        result == 40 -> :correct
        true -> :unknown
      end

    put_state(component, :result, label)
  end

  def action(:async_dynamic_call, _params, component) do
    # Explicit call to trick Hologram into including ModuleFixture3.is_integer/1 in the bundle.
    # TODO: replace with MFA whitelisting once it's supported in Hologram.
    ModuleFixture3.is_integer(0)

    result =
      :helpers
      |> JS.call(:asyncSum, [17, 16])
      |> Task.await()

    module = ModuleFixture3
    is_int = module.is_integer(result)

    put_state(component, :result, {result, is_int})
  end

  def action(:async_eval, _params, component) do
    result =
      "new Promise(resolve => setTimeout(() => resolve(88), 50))"
      |> JS.eval()
      |> Task.await()

    put_state(component, :result, {result, is_integer(result)})
  end

  def action(:async_exec, _params, component) do
    result =
      "return new Promise(resolve => setTimeout(() => resolve(66), 50))"
      |> JS.exec()
      |> Task.await()

    put_state(component, :result, {result, is_integer(result)})
  end

  def action(:async_get, _params, component) do
    result =
      :promiseValue
      |> JS.get(:data)
      |> Task.await()

    put_state(component, :result, {result, is_integer(result)})
  end

  def action(:async_new, _params, component) do
    obj =
      :AsyncCounter
      |> JS.new([50])
      |> Task.await()

    result = JS.get(obj, :value)

    put_state(component, :result, {result, is_integer(result)})
  end

  # The compiled Erlang function awaits through this page's awaited_sum/2.
  def action(:async_compiled_erlang, _params, component) do
    result = :compiled_fixture.add_awaited(19, 23)

    put_state(component, :result, {result, is_integer(result)})
  end

  # The compiled Erlang function returns a lambda that awaits through this page's awaited_sum/2.
  def action(:async_compiled_erlang_fun, _params, component) do
    add = :compiled_fixture.awaited_adder(19)
    result = add.(23)

    put_state(component, :result, {result, is_integer(result)})
  end

  # The operator is written out as a call, since `or` in a function body compiles to a case.
  # Its left operand is itself a call that awaits.
  def action(:async_orelse, _params, component) do
    result = :erlang.orelse(await_sum(20, 23) == 42, :orelse_right)

    put_state(component, :result, result)
  end

  def action(:async_with, _params, component) do
    sum =
      :helpers
      |> JS.call(:asyncSum, [18, 22])
      |> Task.await()

    result =
      with n when is_integer(n) <- sum,
           40 <- n do
        {:ok, n}
      else
        _other -> :error
      end

    put_state(component, :result, result)
  end

  # Enum.filter/2 runs its own compiled recursion rather than a ported function.
  def action(:callback_enum_filter, _params, component) do
    result = Enum.filter([1, 2, 3, 4], fn x -> await_sum(x, 0) > 2 end)

    put_state(component, :result, result)
  end

  def action(:callback_enum_map_capture, _params, component) do
    result = Enum.map([10, 20, 30], &add_ten/1)

    put_state(component, :result, result)
  end

  def action(:callback_enum_map_fn, _params, component) do
    result = Enum.map([10, 20, 30], fn x -> await_sum(x, 10) end)

    put_state(component, :result, result)
  end

  # Only item 10,000 awaits, so the action pauses deep in the recursion and has to finish the list after.
  def action(:callback_enum_map_long_list, _params, component) do
    result =
      1..10_001
      |> Enum.to_list()
      |> Enum.map(fn x -> if x == 10_000, do: await_sum(x, 5), else: x end)
      |> Enum.drop(9_998)

    put_state(component, :result, result)
  end

  # A map goes through the Enumerable protocol's implementation for maps.
  def action(:callback_enum_map_over_map, _params, component) do
    result = Enum.map(%{a: 1, b: 2}, fn {key, value} -> {key, await_sum(value, 10)} end)

    put_state(component, :result, result)
  end

  # The compiled binary:replace/3 passes the callback on to replace/4, which calls it for each match.
  def action(:callback_compiled_binary_replace, _params, component) do
    result =
      :binary.replace("abc", "b", fn match -> <<await_sum(:binary.first(match), 1)>> end)

    put_state(component, :result, result)
  end

  # The compiled maps:fold/3 calls the callback for each entry.
  def action(:callback_compiled_maps_fold, _params, component) do
    result = :maps.fold(fn _key, value, acc -> await_sum(value, acc) end, 100, %{a: 1, b: 2})

    put_state(component, :result, result)
  end

  # The compiled Erlang function applies its own map_each/2, named at run time, to the callback.
  def action(:callback_compiled_erlang_apply, _params, component) do
    result = :compiled_fixture.apply_map(:map_each, fn x -> await_sum(x, 10) end, [10, 20])

    put_state(component, :result, result)
  end

  # The compiled Erlang function calls the callback, then returns what calling it again returns.
  def action(:callback_compiled_erlang_fun_last, _params, component) do
    result = :compiled_fixture.apply_twice(fn x -> await_sum(x, 10) end, 1)

    put_state(component, :result, result)
  end

  # The compiled Erlang function hands the callback to lists:map/2 inside its own lambda.
  def action(:callback_compiled_erlang_lambda, _params, component) do
    result = :compiled_fixture.map_through_lambda(fn x -> await_sum(x, 10) end, [1, 2])

    put_state(component, :result, result)
  end

  # The compiled Erlang function calls the callback from its own recursive helper.
  def action(:callback_compiled_erlang_local, _params, component) do
    result = :compiled_fixture.map_each(fn x -> await_sum(x, 10) end, [10, 20, 30])

    put_state(component, :result, result)
  end

  # The compiled Erlang function passes the callback on to a compiled function of another module.
  def action(:callback_compiled_erlang_remote, _params, component) do
    result = :compiled_fixture_caller.map_each_tagged(fn x -> await_sum(x, 10) end, [10, 20, 30])

    put_state(component, :result, result)
  end

  # DB.transaction/2 is ported by hand, and the callback it calls can't wait.
  def action(:callback_db_transaction, _params, component) do
    result = DB.transaction(fn -> {:ok, await_sum(1, 2)} end)

    put_state(component, :result, result)
  end

  def action(:callback_enum_reduce, _params, component) do
    result = Enum.reduce([1, 2, 3], 100, fn x, acc -> await_sum(x, acc) end)

    put_state(component, :result, result)
  end

  def action(:callback_enum_sort_by, _params, component) do
    result = Enum.sort_by([2, 3, 1], fn x -> await_sum(-x, 10) end)

    put_state(component, :result, result)
  end

  # JavaScript calls the callback itself, so it gets a plain value even though the action waits.
  def action(:callback_js_in_waiting_action, _params, component) do
    multiplier = await_sum(1, 2)
    result = JS.call(:helpers, :mapArray, [[1, 2, 3], fn x -> x * multiplier end])

    put_state(component, :result, result)
  end

  def action(:callback_nested, _params, component) do
    result = Enum.map([[10], [20, 30]], fn list -> Enum.map(list, &add_ten/1) end)

    put_state(component, :result, result)
  end

  def action(:callback_own_function, _params, component) do
    result = twice(&add_ten/1, 1)

    put_state(component, :result, result)
  end

  def action(:callback_task_await_capture, _params, component) do
    tasks = [JS.call(:helpers, :asyncSum, [1, 2]), JS.call(:helpers, :asyncSum, [3, 4])]
    result = Enum.map(tasks, &Task.await/1)

    put_state(component, :result, result)
  end

  # The compiled URI.encode/2 calls the callback for each byte of a binary comprehension, and keeps
  # the byte for any truthy result.
  def action(:callback_uri_encode, _params, component) do
    result = URI.encode("é b", fn char -> if await_sum(char, 0) != ?\s, do: :keep end)

    put_state(component, :result, result)
  end

  # IO.warn_once/3 is ported by hand, but the callback it calls can wait.
  def action(:callback_warn_once, _params, component) do
    result = IO.warn_once(:my_key, fn -> "sum: #{await_sum(1, 2)}" end, 0)

    put_state(component, :result, result)
  end

  def action(:call_async_method, _params, component) do
    result =
      :helpers
      |> JS.call(:asyncSum, [10, 20])
      |> Task.await()

    put_state(component, :result, {result, is_integer(result)})
  end

  def action(:call_promise_method, _params, component) do
    result =
      :helpers
      |> JS.call(:promiseSum, [100, 200])
      |> Task.await()

    put_state(component, :result, {result, is_integer(result)})
  end

  def action(:store_task_fun, _params, component) do
    put_state(component, :stored_fun, fn -> JS.call(:helpers, :asyncSum, [30, 12]) end)
  end

  def action(:store_waiting_fun, _params, component) do
    put_state(component, :stored_fun, fn -> await_sum(30, 12) end)
  end

  defp add_ten(x) do
    await_sum(x, 10)
  end

  def awaited_sum(a, b) do
    :helpers
    |> JS.call(:asyncSum, [a, b])
    |> Task.await()
  end

  defp await_sum(a, b) do
    awaited_sum(a, b)
  end

  def load, do: await_sum(19, 23)

  # The call isn't the last one, so the function goes on after the wait.
  defp load_through(handler) do
    result = handler.load()

    {result, true}
  end

  defp twice(fun, x) do
    x
    |> fun.()
    |> fun.()
  end
end
