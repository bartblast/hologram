defmodule HologramFeatureTests.NegativeZeroPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/negative-zero"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="strict_equality"> Strict equality </button>
      <button $click="case_pattern"> Case pattern </button>
      <button $click="function_clause"> Function clause </button>
      <button $click="nested_strict_equality"> Nested strict equality </button>
      <button $click="guard_in"> Guard in </button>
      <button $click="bitstring_segment"> Bitstring segment </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  def action(:strict_equality, _params, component) do
    put_result(component, wrap_term(-0.0) === wrap_term(0.0))
  end

  def action(:case_pattern, _params, component) do
    result =
      case wrap_term(0.0) do
        -0.0 -> :negative_zero
        _value -> :other
      end

    put_result(component, result)
  end

  def action(:function_clause, _params, component) do
    put_result(component, match_negative_zero(wrap_term(0.0)))
  end

  def action(:nested_strict_equality, _params, component) do
    put_result(component, {wrap_term(-0.0)} === {wrap_term(0.0)})
  end

  def action(:guard_in, _params, component) do
    put_result(component, match_in_guard(wrap_term(0.0)))
  end

  def action(:bitstring_segment, _params, component) do
    result =
      case {wrap_term(0.0), wrap_term(<<-0.0::float>>)} do
        {x, <<x::float>>} -> :same
        _value -> :other
      end

    put_result(component, result)
  end

  defp match_in_guard(x) when x in [-0.0, 1.0], do: :listed
  defp match_in_guard(_x), do: :other

  defp match_negative_zero(-0.0), do: :negative_zero
  defp match_negative_zero(_value), do: :other

  defp put_result(component, result) do
    put_state(component, :result, inspect(result))
  end
end
