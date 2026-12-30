# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module87 do
  def elixir_eval(erl_forms, env), do: :elixir.eval_forms(erl_forms, [], env)

  def erlang_eval(erl_form), do: :erl_eval.expr(erl_form, [])

  def erlang_eval_by_name(module, erl_form), do: module.expr(erl_form, [])

  def erlang_eval_string(code), do: :erl_eval.eval_str(code)
end
