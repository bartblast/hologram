defmodule Hologram.Test.Differential do
  @moduledoc false

  # Compares the results of functions compiled by the bytecode compiler, run on the JS runtime,
  # with the results of the same functions run on the BEAM.

  alias Hologram.Test.BytecodeRunner

  # Stands in for a pid, port, ref or fun on both sides, whose text isn't compared.
  @opaque_marker __MODULE__.Opaque

  @opaque_types [:anonymous_function, :pid, :port, :reference]

  @type comparison ::
          :same
          | {:skipped, {:missing, mfa}}
          | {:different, BytecodeRunner.js_result(), BytecodeRunner.js_result()}

  @doc """
  Compares a `BytecodeRunner.run_beam_with_stacktrace/2` result with a `BytecodeRunner.run_js/4`
  result of the same call.

  Values are the same when equal with `===`, where a pid, port, ref or fun on the BEAM matches a
  `{:js_term, type, _text}` of the same type on JS. Errors are the same when their kinds and
  Erlang reasons are: the exception structs the JS runtime raises in place of a reason are mapped
  back to it, and a function_clause error compares the module, function and args of the function
  that raised it, or its arity when JS has no args. Messages aren't compared. A call that reached
  a function missing on the client is skipped, and a JS crash is always different.

  A different result holds both sides in their compared form, without the stacktrace.
  """
  @spec compare(BytecodeRunner.result_with_stacktrace(), BytecodeRunner.js_result()) ::
          comparison
  def compare(_beam_result, {:missing, mfa}), do: {:skipped, {:missing, mfa}}

  def compare(beam_result, js_result) do
    beam = beam_form(beam_result)
    js = js_form(js_result)

    if same?(beam, js), do: :same, else: {:different, beam, js}
  end

  defp beam_form({:ok, value}), do: {:ok, value}

  defp beam_form(
         {:error, :error, :function_clause, [{module, function, args, _location} | _frames]}
       ) do
    {:error, :error, {:function_clause, module, function, args}}
  end

  defp beam_form({:error, kind, reason, _stacktrace}), do: {:error, kind, reason}

  defp js_form({:error, :error, value}), do: {:error, :error, reason(value)}

  defp js_form(result), do: result

  # The structs built by the raise helpers of interpreter.mjs, mapped back to the BEAM's reasons.
  # A FunctionClauseError from raiseFunctionClauseErrorMsg has only a message, no function.
  defp reason(%{__struct__: FunctionClauseError} = error) when not is_map_key(error, :module),
    do: :function_clause

  defp reason(%FunctionClauseError{module: module, function: function, args: nil, arity: arity}),
    do: {:function_clause, module, function, arity}

  defp reason(%FunctionClauseError{module: module, function: function, args: args}),
    do: {:function_clause, module, function, args}

  defp reason(%UndefinedFunctionError{}), do: :undef

  defp reason(%MatchError{term: term}), do: {:badmatch, term}

  defp reason(%CaseClauseError{term: term}), do: {:case_clause, term}

  defp reason(%TryClauseError{term: term}), do: {:try_clause, term}

  defp reason(%WithClauseError{term: term}), do: {:with_clause, term}

  defp reason(%BadMapError{term: term}), do: {:badmap, term}

  defp reason(%BadFunctionError{term: term}), do: {:badfun, term}

  defp reason(%BadArityError{function: function, args: args}), do: {:badarity, {function, args}}

  defp reason(%ArgumentError{}), do: :badarg

  defp reason(value), do: value

  # A bare function_clause on JS, raised as a term, names no function to compare.
  defp same?(
         {:error, :error, {:function_clause, _module, _function, _args}},
         {:error, :error, :function_clause}
       ),
       do: true

  # The BEAM frame or the JS error can carry the arity alone, in place of the args.
  defp same?(
         {:error, :error, {:function_clause, module, function, beam_args}},
         {:error, :error, {:function_clause, module, function, js_args}}
       )
       when is_integer(beam_args) or is_integer(js_args),
       do: arity(beam_args) == arity(js_args)

  defp same?(beam, js), do: beam_opaque(beam) === js_opaque(js)

  defp arity(args) when is_list(args), do: length(args)

  defp arity(arity), do: arity

  defp beam_opaque(term) when is_pid(term), do: {@opaque_marker, :pid}

  defp beam_opaque(term) when is_port(term), do: {@opaque_marker, :port}

  defp beam_opaque(term) when is_reference(term), do: {@opaque_marker, :reference}

  defp beam_opaque(term) when is_function(term), do: {@opaque_marker, :anonymous_function}

  defp beam_opaque(term), do: walk(term, &beam_opaque/1)

  defp js_opaque({:js_term, type, text}) when type in @opaque_types and is_binary(text),
    do: {@opaque_marker, type}

  defp js_opaque(term), do: walk(term, &js_opaque/1)

  defp walk([head | tail], fun), do: [fun.(head) | walk_tail(tail, fun)]

  defp walk(term, fun) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.map(fun)
    |> List.to_tuple()
  end

  # Through :maps.to_list/1, since a map can be a struct, which isn't enumerable.
  defp walk(term, fun) when is_map(term) do
    term
    |> :maps.to_list()
    |> Map.new(fn {key, value} -> {fun.(key), fun.(value)} end)
  end

  defp walk(term, _fun), do: term

  defp walk_tail(tail, fun) when is_list(tail), do: walk(tail, fun)

  defp walk_tail(tail, fun), do: fun.(tail)
end
