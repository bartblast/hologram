defmodule HologramFeatureTests.StacktraceFixture do
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  # The function raises on every path, so it never returns.
  @dialyzer {:no_return, raise_error: 1}

  # Raises inside a function given to an Enum function and returns the name and arity of each frame
  # of this module and of Enum.
  #
  # Raises on the first item, since from the second item on the server's trace has two frames of
  # Enum.map/2's recursive function, while the client merges them, as both are on one line (#2897).
  def enum_frames(scenario) do
    {:not_raised, run_enum(scenario, wrap_term([:raise, 1]))}
  rescue
    _error ->
      __STACKTRACE__
      |> Enum.take_while(fn {module, _name, _arity, _location} ->
        module in [__MODULE__, Enum]
      end)
      |> Enum.map(fn {module, name, arity, _location} -> {module, name, arity} end)
  end

  def raise_error(x) do
    {x, raise("raised in a remote function")}
  end

  # Raises inside the given construct and returns the error's message together
  # with the raising frame's name and arity.
  def raising_function(scenario) do
    {:not_raised, run(scenario)}
  rescue
    error ->
      [{_module, name, arity, _location} | _rest] = __STACKTRACE__
      {Exception.message(error), name, arity}
  end

  # Each function below raises only under a condition and uses its outer
  # variables otherwise, or the BEAM's optimizer would drop the variables and
  # change the arities of the generated functions.

  defp closure(outer) do
    fn value ->
      if value == :raise, do: :erlang.error(:function_clause), else: {value, outer}
    end
  end

  defp comprehension(values, outer) do
    for value <- values do
      if value == :raise, do: :erlang.error(:function_clause), else: {value, outer}
    end
  end

  # Without wrap_term/1 Dialyzer finds that some of the functions always raise.

  defp run(:closure) do
    # The function is called outside the function that creates it, or the BEAM's
    # optimizer would merge the two.
    closure(1).(:raise)
  end

  defp run(:comprehension), do: comprehension([:raise], 1)

  defp run(:then_with_call), do: then_with_call(:raise, 1)

  defp run(:then_with_variable), do: then_with_variable(wrap_term(:raise), 1)

  defp run(:with_else), do: with_else(wrap_term({:error, :raise}), 1)

  # The results land in tuples, or the BEAM's last-call optimization would drop this function's frame.

  defp run_enum(:filter, values) do
    {:ok, Enum.filter(values, fn value -> value != :raise or raise("raised in Enum.filter") end)}
  end

  defp run_enum(:map, values) do
    {:ok, Enum.map(values, fn value -> value != :raise or raise("raised in Enum.map") end)}
  end

  defp run_enum(:reduce, values) do
    {:ok,
     Enum.reduce(values, 0, fn value, acc ->
       if value == :raise, do: raise("raised in Enum.reduce"), else: acc + value
     end)}
  end

  defp then_with_call(arg, outer) do
    then(wrap_term(arg), fn value ->
      if value == :raise, do: :erlang.error(:function_clause), else: {value, outer}
    end)
  end

  defp then_with_variable(arg, outer) do
    then(arg, fn value ->
      if value == :raise, do: :erlang.error(:function_clause), else: {value, outer}
    end)
  end

  defp with_else(result, outer) do
    # credo:disable-for-next-line Credo.Check.Readability.WithSingleClause
    with {:ok, value} <- result do
      value
    else
      {:error, reason} ->
        if reason == :raise, do: :erlang.error(:function_clause), else: {reason, outer}
    end
  end
end
