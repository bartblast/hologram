defmodule HologramFeatureTests.ControlFlow.UnlessPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  @dialyzer {:no_match, action: 3}

  route "/control-flow/unless"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="reset"> Reset </button>
    </p>
    <p>
      <button $click="basic_case"> Basic case </button>
      <button $click={:multiple_expression_condition, expr: false}> Multiple-expression condition </button>
      <button $click="multiple_expression_unless_body"> Multiple-expression unless body </button>
      <button $click="unmet_condition_no_else_body"> Unmet condition, no else body </button>
      <button $click="single_expression_else_body"> Single-expression else body </button>
      <button $click="multiple_expression_else_body"> Multiple-expression else body </button>
      <button $click={:vars_scoping_in_unless_body, expr: false}> Vars scoping in unless body </button>
      <button $click={:vars_scoping_in_else_body, expr: true}> Vars scoping in else body </button>
      <button $click={:error_in_condition, flag: true}> Error in condition </button>
      <button $click="error_in_unless_body"> Error in unless body </button>
      <button $click="error_in_else_body"> Error in else body </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # single-expression condition / single-expression unless body / no else expression
  def action(:basic_case, _params, component) do
    result =
      unless false do
        :a
      end

    put_state(component, :result, result)
  end

  def action(:multiple_expression_condition, params, component) do
    # credo:disable-for-lines:2 Credo.Check.Readability.ParenthesesInCondition
    result =
      unless (
               true
               params.expr
             ) do
        :a
      end

    put_state(component, :result, result)
  end

  def action(:multiple_expression_unless_body, _params, component) do
    result =
      unless false do
        :x
        :a
      end

    put_state(component, :result, result)
  end

  def action(:unmet_condition_no_else_body, _params, component) do
    result =
      unless true do
        :a
      end

    put_state(component, :result, result)
  end

  def action(:single_expression_else_body, _params, component) do
    # credo:disable-for-lines:2 Credo.Check.Refactor.UnlessWithElse
    result =
      unless true do
        :a
      else
        :b
      end

    put_state(component, :result, result)
  end

  def action(:multiple_expression_else_body, _params, component) do
    # credo:disable-for-lines:2 Credo.Check.Refactor.UnlessWithElse
    result =
      unless true do
        :a
      else
        :b
        :c
      end

    put_state(component, :result, result)
  end

  def action(:vars_scoping_in_unless_body, params, component) do
    z = 3

    # credo:disable-for-lines:4 /Credo.Check.Readability.ParenthesesInCondition|Credo.Check.Refactor.MatchInCondition/
    result =
      unless (
               x = 1
               y = 2
               params.expr
             ) do
        x = x + 10
        {x, y, z}
      end

    put_state(component, :result, {x, y, z, result})
  end

  def action(:vars_scoping_in_else_body, params, component) do
    z = 3

    # credo:disable-for-lines:4 /Readability.ParenthesesInCondition|Refactor.MatchInCondition|Refactor.UnlessWithElse/
    result =
      unless (
               x = 1
               y = 2
               params.expr
             ) do
        :a
      else
        x = x + 10
        {x, y, z}
      end

    put_state(component, :result, {x, y, z, result})
  end

  def action(:error_in_condition, params, _component) do
    # The trailing params.expr keeps the condition dynamic so the Elixir 1.20 type checker
    # doesn't flag it as constant. It is never reached at runtime, because maybe_raise_error/1
    # raises first (the feature test always sets flag to true).
    # credo:disable-for-next-line Credo.Check.Readability.ParenthesesInCondition
    unless (
             maybe_raise_error(params.flag)
             params.expr
           ) do
      :a
    end
  end

  def action(:error_in_unless_body, _params, _component) do
    unless false do
      raise ArgumentError, "my message"
    end
  end

  def action(:error_in_else_body, _params, _component) do
    # credo:disable-for-next-line Credo.Check.Refactor.UnlessWithElse
    unless true do
      :a
    else
      raise ArgumentError, "my message"
    end
  end

  def action(:reset, _params, component) do
    put_state(component, :result, nil)
  end

  defp maybe_raise_error(flag) do
    if flag, do: raise(RuntimeError, "my message")
  end
end
