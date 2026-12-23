defmodule Hologram.Compiler.Bytecode.ProtocolDispatcher do
  @moduledoc """
  Prunes the dispatcher of a consolidated protocol's BEAM: drops the implementations for built-in
  types that a bundle doesn't ship, so the code compiled from it to JS (see
  `Hologram.Compiler.Bytecode`) names none of them. The bytecode counterpart of the protocol
  dispatcher prune in `Hologram.Compiler.prune_module_def/4`, with the same clause rule, so both
  compilers keep the same implementations.

  A clause of `impl_for/1` or `struct_impl_for/1` is dropped when its body is a single atom naming
  one of the given implementations. The clauses that call `struct_impl_for/1` or give a struct's
  implementation always stay. Dropping the `Any` catch-all makes a value no kept clause matches
  raise `FunctionClauseError`, like the IR prune does.

  The module is pruned on its Erlang abstract forms, read from the BEAM's debug info and compiled
  back to a BEAM binary in memory, not on its instructions: the Erlang compiler inlines
  `struct_impl_for/1` into `impl_for/1`, as a select_val and a chain of type tests whose layout is
  the compiler's own. The inlining is turned off in the pruned module, and the clauses get the
  location of their function in place of the 0 consolidation gives them, so a value no kept clause
  matches raises in `impl_for/1` or `struct_impl_for/1`, as with the IR prune, not in a function the
  compiler names `-inlined-impl_for/1-`.
  """

  alias Hologram.Compiler.Bytecode.ErlangForms

  @dispatcher_functions [{:impl_for, 1}, {:struct_impl_for, 1}]

  @doc """
  Returns the given BEAM binary with the `impl_for/1` and `struct_impl_for/1` clauses that give one
  of the dropped implementations removed (see the moduledoc). Implementations are given by name,
  like `"Elixir.String.Chars.Atom"`.

  Returns the same binary when no implementation is dropped, the module isn't a protocol or none
  of its clauses gives a dropped implementation. A function whose every clause is dropped keeps
  one that matches nothing, so it raises `FunctionClauseError` for every value.

  Raises `Hologram.CompileError` when the protocol has no debug info, or when its pruned forms
  don't compile.
  """
  @spec prune(binary, MapSet.t(String.t())) :: binary
  def prune(binary, dropped_impls) do
    with true <- MapSet.size(dropped_impls) > 0,
         {:ok, module} <- protocol_module(binary) do
      {forms, compile_opts} = read_forms!(binary, module)
      new_forms = Enum.map(forms, &prune_form(&1, dropped_impls))

      if new_forms == forms do
        binary
      else
        new_forms
        |> Enum.map(&without_inline_attribute/1)
        |> ErlangForms.compile!(
          module,
          [:debug_info | without_inline(compile_opts)],
          "with its protocol dispatcher pruned"
        )
      end
    else
      _not_pruned -> binary
    end
  end

  # The clause rule of Hologram.Compiler's protocol dispatcher prune.
  defp dropped_clause?(
         {:clause, _anno, _args, _guards, [{:atom, _atom_anno, name}]},
         dropped_impls
       ) do
    MapSet.member?(dropped_impls, Atom.to_string(name))
  end

  defp dropped_clause?(_clause, _dropped_impls), do: false

  defp compile_opts({:elixir_v1, meta, _specs}), do: Map.get(meta, :compile_opts, [])

  defp compile_opts({_forms, compile_opts}) when is_list(compile_opts), do: compile_opts

  defp compile_opts(_data), do: []

  defp debug_info_error(module) do
    Hologram.CompileError.exception(
      message:
        "#{inspect(module)} has no debug info, so the implementations a page doesn't use can't be " <>
          "pruned from its protocol dispatcher. A protocol is always compiled with debug info, so " <>
          "it was stripped from the BEAM file."
    )
  end

  # A clause that matches nothing, for a function whose every clause is dropped: Erlang has no
  # function without clauses.
  defp no_match_clause(anno) do
    {:clause, anno, [{:var, anno, :_}], [[{:atom, anno, false}]], [{:atom, anno, nil}]}
  end

  # Read the exports before the debug info, which costs far more to decode, see
  # ServerOnlyDefaults.read_elixir_data/1.
  defp protocol_module(binary) do
    {:ok, {module, [exports: exports]}} = :beam_lib.chunks(binary, [:exports])
    if {:__protocol__, 1} in exports, do: {:ok, module}, else: :error
  end

  defp prune_form({:function, anno, name, arity, clauses} = form, dropped_impls)
       when {name, arity} in @dispatcher_functions do
    case Enum.reject(clauses, &dropped_clause?(&1, dropped_impls)) do
      ^clauses -> form
      [] -> {:function, anno, name, arity, [no_match_clause(anno)]}
      kept -> {:function, anno, name, arity, with_location(kept, anno)}
    end
  end

  defp prune_form(form, _dropped_impls), do: form

  # The forms and the options the module was compiled with, from Elixir's debug info, or from the
  # Erlang debug info of a BEAM that prune/2 or ServerOnlyDefaults.hide/1 already rewrote.
  defp read_forms!(binary, module) do
    with {:ok, {^module, [debug_info: {:debug_info_v1, backend, data}]}} <-
           :beam_lib.chunks(binary, [:debug_info]),
         {:ok, forms} <- backend.debug_info(:erlang_v1, module, data, []) do
      {forms, compile_opts(data)}
    else
      _no_debug_info -> raise debug_info_error(module)
    end
  end

  # Gives the forms located at 0, like the clauses consolidation generates, the location of the
  # function, since the Erlang compiler raises the function_clause error of a function whose clauses
  # are located at 0 in a -inlined-<name>/<arity>- function, not in the function itself.
  defp with_location(clauses, function_anno) do
    location =
      case :erl_anno.location(function_anno) do
        0 -> 1
        location -> location
      end

    relocate = fn anno ->
      if :erl_anno.location(anno) == 0, do: :erl_anno.set_location(location, anno), else: anno
    end

    Enum.map(clauses, &:erl_parse.map_anno(relocate, &1))
  end

  defp without_inline(compile_opts) do
    Enum.reject(compile_opts, &match?({:inline, _functions}, &1))
  end

  defp without_inline_attribute({:attribute, anno, :compile, opts}) when is_list(opts) do
    {:attribute, anno, :compile, without_inline(opts)}
  end

  defp without_inline_attribute({:attribute, anno, :compile, {:inline, _functions}}) do
    {:attribute, anno, :compile, []}
  end

  defp without_inline_attribute(form), do: form
end
