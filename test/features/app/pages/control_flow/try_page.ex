defmodule HologramFeatureTests.ControlFlow.TryPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Kernel, except: [inspect: 1]

  alias HologramFeatureTests.ModuleFixture2
  alias HologramFeatureTests.StructFixture1

  @dialyzer {:no_match, action: 3}

  route "/control-flow/try"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <strong>Controls</strong>
      <button $click="reset"> Reset </button>
    </p>
    <p>
      <strong>Rescue clauses</strong>
      <button $click="rescue_without_module"> Rescue without a module </button>
      <button $click="rescue_with_single_module"> Rescue with a single module </button>
      <button $click="rescue_with_multiple_modules"> Rescue with multiple modules </button>
      <button $click="rescue_unmatched_module"> Rescue unmatched module </button>
      <button $click="rescue_bare_reason"> Rescue bare reason </button>
      <button $click="rescue_reason_with_stacktrace"> Rescue reason with stacktrace </button>
      <button $click="rescue_reason_without_stacktrace"> Rescue reason without stacktrace </button>
      <button $click="rescue_reraise"> Rescue reraise </button>
    </p>
    <p>
      <strong>Catch clauses</strong>
      <button $click="catch_throw"> Catch throw </button>
      <button $click="catch_exit"> Catch exit </button>
      <button $click="catch_error"> Catch error </button>
      <button $click="catch_struct_throw"> Catch struct throw </button>
      <button $click="catch_unmatched_kind"> Catch unmatched kind </button>
      <button $click="catch_undef"> Catch undef </button>
      <button $click="catch_badfun"> Catch badfun </button>
      <button $click="catch_badarity"> Catch badarity </button>
      <button $click="catch_badmap"> Catch badmap </button>
      <button $click="catch_badmatch"> Catch badmatch </button>
      <button $click="catch_case_clause"> Catch case_clause </button>
      <button $click="catch_function_clause"> Catch function_clause </button>
      <button $click="catch_elixir_function_clause"> Catch Elixir function_clause </button>
      <button $click="catch_anonymous_function_clause"> Catch anonymous function_clause </button>
      <button $click="catch_raising_guard"> Catch raising guard </button>
      <button $click="catch_raising_guard_unmatched"> Catch unmatched after raising guard </button>
    </p>
    <p>
      <strong>Function clause errors</strong>
      <button $click="rescue_function_clause"> Rescue function_clause </button>
      <button $click="blame_function_clause"> Blame function_clause </button>
      <button $click="raise_function_clause"> Raise function_clause </button>
    </p>
    <p>
      <strong>Stacktrace</strong>
      <button $click="raise_caught_reason"> Raise caught reason </button>
      <button $click="reraise_stacktrace"> Reraise stacktrace </button>
      <button $click="stacktrace"> Stacktrace </button>
    </p>
    <p>
      <strong>Else clauses</strong>
      <button $click="else_with_match"> Else with a match </button>
      <button $click="else_without_match"> Else without a match </button>
      <button $click="else_with_struct_pattern"> Else with a struct pattern </button>
      <button $click="else_with_raising_guard"> Else with a raising guard </button>
    </p>
    <p>
      <strong>After block</strong>
      <button $click="after_keeps_result"> After keeps result </button>
      <button $click="after_runs_on_success"> After runs on success </button>
      <button $click="after_runs_on_failure"> After runs on failure </button>
    </p>
    <p>
      <strong>Variable scoping</strong>
      <button $click="do_vars_do_not_leak"> Do block vars do not leak </button>
      <button $click="clause_vars_do_not_leak"> Clause vars do not leak </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:after_keeps_result, _params, component) do
    result =
      try do
        :body_result
      after
        :ignored
      end

    put_state(component, :result, result)
  end

  def action(:after_runs_on_failure, _params, _component) do
    # credo:disable-for-next-line Credo.Check.Readability.PreferImplicitTry
    try do
      raise ArgumentError, "boom"
    after
      raise RuntimeError, "after ran"
    end
  end

  def action(:after_runs_on_success, _params, _component) do
    # credo:disable-for-next-line Credo.Check.Readability.PreferImplicitTry
    try do
      :ok
    after
      raise RuntimeError, "after ran"
    end
  end

  def action(:blame_function_clause, _params, component) do
    term = wrap_term(:not_a_list)

    result =
      try do
        :lists.sort(term)
      rescue
        e ->
          {blamed, _stacktrace} = Exception.blame(:error, e, __STACKTRACE__)
          {:blamed, Exception.message(blamed)}
      end

    put_state(component, :result, result)
  end

  def action(:catch_anonymous_function_clause, _params, component) do
    fun = fn 1 -> :one end
    arg = wrap_term(2)

    result =
      try do
        fun.(arg)
      catch
        :error, :function_clause -> :caught_anonymous_function_clause
      end

    put_state(component, :result, result)
  end

  def action(:catch_badarity, _params, component) do
    fun = wrap_term(fn x -> x end)

    result =
      try do
        fun.(1, 2)
      catch
        :error, {:badarity, {_fun, args}} -> {:caught_badarity, args}
      end

    put_state(component, :result, result)
  end

  def action(:catch_badfun, _params, component) do
    term = wrap_term(:not_a_fun)

    result =
      try do
        term.(1)
      catch
        :error, {:badfun, value} -> {:caught_badfun, value}
      end

    put_state(component, :result, result)
  end

  def action(:catch_badmap, _params, component) do
    term = wrap_term(:not_a_map)

    result =
      try do
        map_size(term)
      catch
        :error, {:badmap, value} -> {:caught_badmap, value}
      end

    put_state(component, :result, result)
  end

  def action(:catch_badmatch, _params, component) do
    fun = wrap_term(:abc)

    result =
      try do
        IO.warn("text", file: "a.ex", module: __MODULE__, function: fun)
      catch
        :error, {:badmatch, value} -> {:caught_badmatch, value}
      end

    put_state(component, :result, result)
  end

  def action(:catch_case_clause, _params, component) do
    pretty = wrap_term(:abc)

    result =
      try do
        Kernel.inspect(1, pretty: pretty)
      catch
        :error, {:case_clause, value} -> {:caught_case_clause, value}
      end

    put_state(component, :result, result)
  end

  def action(:catch_elixir_function_clause, _params, component) do
    x = wrap_term(4)
    y = wrap_term(5)

    result =
      try do
        ModuleFixture2.fun_5(x, y)
      catch
        :error, :function_clause -> :caught_elixir_function_clause
      end

    put_state(component, :result, result)
  end

  def action(:catch_error, _params, component) do
    result =
      try do
        raise RuntimeError, "my message"
      catch
        :error, reason -> {:caught_error, reason.message}
      end

    put_state(component, :result, result)
  end

  def action(:catch_exit, _params, component) do
    result =
      try do
        exit("my reason")
      catch
        :exit, reason -> {:caught_exit, reason}
      end

    put_state(component, :result, result)
  end

  def action(:catch_function_clause, _params, component) do
    term = wrap_term(:not_a_list)

    result =
      try do
        :lists.sort(term)
      catch
        :error, :function_clause -> :caught_function_clause
      end

    put_state(component, :result, result)
  end

  def action(:catch_raising_guard, _params, component) do
    result =
      try do
        throw([])
      catch
        x when hd(x) === 1 -> :first
        _x -> :second
      end

    put_state(component, :result, result)
  end

  def action(:catch_raising_guard_unmatched, _params, component) do
    result =
      try do
        try do
          throw([])
        catch
          x when hd(x) === 1 -> :first
        end
      catch
        value -> {:rethrown, value}
      end

    put_state(component, :result, result)
  end

  def action(:catch_struct_throw, _params, component) do
    result =
      try do
        throw(%StructFixture1{name: "boom", value: 1})
      catch
        :throw, %StructFixture1{value: v} -> {:caught, v}
      end

    put_state(component, :result, result)
  end

  def action(:catch_throw, _params, component) do
    result =
      try do
        throw("my value")
      catch
        value -> {:caught_throw, value}
      end

    put_state(component, :result, result)
  end

  def action(:catch_undef, _params, component) do
    module = wrap_term(StructFixture1)
    fun = wrap_term(:missing_fun)

    result =
      try do
        apply(module, fun, [])
      catch
        :error, :undef -> :caught_undef
      end

    put_state(component, :result, result)
  end

  def action(:catch_unmatched_kind, _params, _component) do
    # credo:disable-for-next-line Credo.Check.Readability.PreferImplicitTry
    try do
      raise RuntimeError, "my message"
    catch
      :throw, value -> {:caught_throw, value}
    end
  end

  def action(:clause_vars_do_not_leak, _params, component) do
    x = wrap_term(1)

    result =
      try do
        raise RuntimeError, "boom"
      rescue
        _exception ->
          x = 2
          x
      end

    put_state(component, :result, {x, result})
  end

  def action(:do_vars_do_not_leak, _params, component) do
    x = wrap_term(1)

    result =
      try do
        x = 2
        x
      after
        nil
      end

    put_state(component, :result, {x, result})
  end

  def action(:else_with_match, _params, component) do
    value = wrap_term(2)

    result =
      try do
        value
      else
        1 -> :else_one
        2 -> :else_two
      after
        nil
      end

    put_state(component, :result, result)
  end

  def action(:else_with_raising_guard, _params, component) do
    value = wrap_term([])

    result =
      try do
        value
      else
        x when hd(x) === 1 -> :first
        _x -> :second
      after
        nil
      end

    put_state(component, :result, result)
  end

  def action(:else_with_struct_pattern, _params, component) do
    value = wrap_term(%StructFixture1{name: "ok", value: 2})

    result =
      try do
        value
      else
        %StructFixture1{value: v} -> {:else_matched, v}
      after
        nil
      end

    put_state(component, :result, result)
  end

  def action(:else_without_match, _params, _component) do
    value = wrap_term(:no_match)

    try do
      value
    else
      :other -> nil
    after
      nil
    end
  end

  def action(:raise_caught_reason, _params, component) do
    put_state(component, :result, caught_reason_message())
  end

  def action(:raise_function_clause, _params, _component) do
    term = wrap_term(:not_a_string)
    String.trim(term)
  end

  def action(:reraise_stacktrace, _params, component) do
    result =
      try do
        try do
          raise "bang"
        rescue
          error -> reraise error, __STACKTRACE__
        end
      rescue
        _exception -> {:reraise_stacktrace, __STACKTRACE__}
      end

    put_state(component, :result, result)
  end

  def action(:rescue_bare_reason, _params, component) do
    result =
      try do
        :erlang.error(:badarg)
      rescue
        e in ArgumentError -> {:rescued_normalized, e.message}
      end

    put_state(component, :result, result)
  end

  def action(:rescue_function_clause, _params, component) do
    term = wrap_term(:not_a_list)

    result =
      try do
        :lists.sort(term)
      rescue
        e in FunctionClauseError ->
          {FunctionClauseError, e.module, e.function, e.arity, Exception.message(e)}
      end

    put_state(component, :result, result)
  end

  def action(:rescue_reason_with_stacktrace, _params, component) do
    result =
      try do
        1
        |> wrap_term()
        |> :erlang.atom_to_list()
      rescue
        e -> Exception.message(e)
      end

    put_state(component, :result, result)
  end

  def action(:rescue_reason_without_stacktrace, _params, component) do
    result =
      try do
        :erlang.open_port({:spawn_executable, "/nosuch_hologram"}, [])
      rescue
        e -> Exception.message(e)
      end

    put_state(component, :result, result)
  end

  def action(:rescue_reraise, _params, _component) do
    # credo:disable-for-next-line Credo.Check.Readability.PreferImplicitTry
    try do
      raise ArgumentError, "my message"
    rescue
      error -> reraise error, __STACKTRACE__
    end
  end

  def action(:rescue_unmatched_module, _params, _component) do
    # credo:disable-for-next-line Credo.Check.Readability.PreferImplicitTry
    try do
      raise RuntimeError, "my message"
    rescue
      e in ArgumentError -> {:rescued_single, e.message}
    end
  end

  def action(:rescue_with_multiple_modules, _params, component) do
    result =
      try do
        raise RuntimeError, "my message"
      rescue
        e in [ArgumentError, RuntimeError] -> {:rescued_multiple, e.message}
      end

    put_state(component, :result, result)
  end

  def action(:rescue_with_single_module, _params, component) do
    result =
      try do
        raise ArgumentError, "my message"
      rescue
        e in ArgumentError -> {:rescued_single, e.message}
      end

    put_state(component, :result, result)
  end

  def action(:rescue_without_module, _params, component) do
    result =
      try do
        raise RuntimeError, "my message"
      rescue
        _exception -> :rescued_any
      end

    put_state(component, :result, result)
  end

  def action(:reset, _params, component) do
    put_state(component, :result, nil)
  end

  def action(:stacktrace, _params, component) do
    result =
      try do
        raise "boom"
      rescue
        _exception -> {:stacktrace, __STACKTRACE__}
      end

    put_state(component, :result, result)
  end

  # The exception's message comes from the arguments in the caught error's stacktrace.
  def caught_reason_message do
    try do
      # credo:disable-for-next-line Credo.Check.Refactor.Apply
      apply(wrap_term(%{a: 1}), :foo, [])
    catch
      :error, reason -> :erlang.raise(:error, reason, __STACKTRACE__)
    end
  rescue
    error in ArgumentError -> Exception.message(error)
  end
end
