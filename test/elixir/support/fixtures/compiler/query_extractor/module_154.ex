# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module154 do
  # Query builders whose helpers are called again while they run, from a function run inside them.

  import Hologram.Query

  def called_twice(messages) do
    count = apply_one(&enter/1, 1) + apply_one(&enter/1, 2)

    take(messages, ^count)
  end

  def capture_ending_after_one_round(messages) do
    count = count_down(1)

    take(messages, ^count)
  end

  def capture_ending_after_three_rounds(messages) do
    count = count_down(3)

    take(messages, ^count)
  end

  def endless_across_processes(messages) do
    count = hand_over(nil)

    take(messages, ^count)
  end

  def endless_across_processes_with_equal_functions(messages) do
    count = hand_over_making_unused(nil)

    take(messages, ^count)
  end

  def endless_capture(messages) do
    count = apply_one(&step/1, 1)

    take(messages, ^count)
  end

  def endless_doubling(messages) do
    count = double_even([1])

    take(messages, ^count)
  end

  def endless_fn(messages) do
    count = loop(1)

    take(messages, ^count)
  end

  def endless_in_another_process(messages) do
    count = __MODULE__.run_in_task(fn x -> count_even(x) end, 1)

    take(messages, ^count)
  end

  def endless_rescued(messages) do
    count = rescued_even(0)

    take(messages, ^count)
  end

  def endless_through_capture_written_twice(messages) do
    _function = &make_restart/1
    count = restart(1)

    take(messages, ^count)
  end

  def endless_through_counting_capture_written_twice(messages) do
    _function = &make_counting_restart/1
    count = counting_restart(1)

    take(messages, ^count)
  end

  def endless_through_helper(messages) do
    count = ping(1)

    take(messages, ^count)
  end

  def endless_through_kept_function(messages) do
    count = call_kept_function(1)

    take(messages, ^count)
  end

  def endless_through_kept_function_with_equal_one(messages) do
    _function = make_kept_function_caller()
    count = call_kept_function(1)

    take(messages, ^count)
  end

  def endless_through_three_helpers(messages) do
    count = double_first([1])

    take(messages, ^count)
  end

  def endless_through_two_helpers(messages) do
    count = count_even(0)

    take(messages, ^count)
  end

  # Called through the module, so the build runs it for real.
  def keep(function) do
    Process.put({__MODULE__, :kept_function}, function)

    1
  end

  def keeping_function(messages) do
    count = __MODULE__.keep(fn _value -> length([fn _other -> 1 end]) end)

    take(messages, ^count)
  end

  # Called through the module, so the build runs it for real.
  def kept_from_earlier_walk, do: Process.get({__MODULE__, :kept_function})

  def kept_function(messages) do
    count = step_calling_kept_function(1)

    take(messages, ^count)
  end

  def making_picker(messages) do
    count = length([make_or_same(0)])

    take(messages, ^count)
  end

  def nested_helper(messages) do
    count =
      [[1], [2]]
      |> map_each(fn row -> map_each(row, fn x -> x + 1 end) end)
      |> List.flatten()
      |> Enum.sum()

    take(messages, ^count)
  end

  def nested_same_fn(messages) do
    _function = make_or_same(0)
    count = apply_one(make_picker(1), make_picker(2))

    take(messages, ^count)
  end

  def nested_same_fn_alone(messages) do
    count = apply_one(make_picker(1), make_picker(2))

    take(messages, ^count)
  end

  def reentered_helper(messages) do
    count = apply_one(fn x -> increment(x) end, 3)

    take(messages, ^count)
  end

  def reentry_ending_after_one_round(messages) do
    count = apply_one(fn x -> if x > 0, do: apply_one(&same/1, 0), else: x end, 1) + 7

    take(messages, ^count)
  end

  def refused_forty_calls_deep(messages) do
    function = Enum.reduce(1..40, &only_zero/1, fn _index, acc -> wrap_rescuing(acc) end)
    count = apply_one(function, 1)

    take(messages, ^count)
  end

  def reused_from_two_places(messages) do
    outer_function = make_caller()
    inner_function = make_caller_elsewhere()
    count = apply_one(outer_function, fn _value -> apply_one(inner_function, &same/1) end)

    take(messages, ^count)
  end

  def reused_in_its_argument(messages) do
    call = fn function -> apply_one(function, 1) end
    count = apply_one(call, fn _value -> apply_one(call, &same/1) end)

    take(messages, ^count)
  end

  # Called through the module, so the build runs it for real.
  def rescuing_each(list, function) do
    Enum.map(list, fn value ->
      try do
        function.(value)
      rescue
        _error -> 0
      end
    end)
  end

  # Called through the module, so the build runs it for real.
  def run_in_failing_task(function, value) do
    fn -> function.(value) end
    |> Task.async()
    |> Task.await(:infinity)
  end

  # Called through the module, so the build runs it for real.
  def run_in_task(function, value) do
    fn ->
      try do
        function.(value)
      rescue
        _error -> 0
      end
    end
    |> Task.async()
    |> Task.await(:infinity)
  end

  def wrapped_forty_times(messages) do
    function = Enum.reduce(1..40, &same/1, fn _index, acc -> wrap(acc) end)
    count = apply_one(function, 1)

    take(messages, ^count)
  end

  def wrapped_in_failing_task(messages) do
    function = wrap(wrap(&same/1))
    count = __MODULE__.run_in_failing_task(function, 1)

    take(messages, ^count)
  end

  def wrapped_twice(messages) do
    count = apply_one(wrap(wrap(&same/1)), 1)

    take(messages, ^count)
  end

  defp apply_one(function, value) do
    [value]
    |> Enum.map(function)
    |> hd()
  end

  defp call_kept_function(x) do
    case __MODULE__.kept_from_earlier_walk() do
      nil -> __MODULE__.keep(make_kept_function_caller())
      function -> apply_one(function, x)
    end
  end

  defp count_down(0), do: 9

  defp count_down(x), do: apply_one(&count_down/1, x - 1)

  defp count_even(x), do: apply_one(fn _value -> count_odd(x + 1) end, 0)

  defp count_odd(x), do: apply_one(fn _value -> count_even(x + 1) end, 0)

  defp counting_restart(x) do
    [x]
    |> Enum.map(&make_counting_restart/1)
    |> hd()
    |> apply_one(0)
  end

  defp double_even(x), do: apply_one(fn _value -> double_odd(x ++ x) end, 0)

  defp double_first(x), do: apply_one(fn _value -> double_second(x ++ x) end, 0)

  defp double_odd(x), do: apply_one(fn _value -> double_even(x ++ x) end, 0)

  defp double_second(x), do: apply_one(fn _value -> double_third(x ++ x) end, 0)

  defp double_third(x), do: apply_one(fn _value -> double_first(x ++ x) end, 0)

  defp enter(x), do: make_unused_capture(x)

  defp hand_over(nil) do
    function = make_handing_over()

    __MODULE__.run_in_task(function, function)
  end

  defp hand_over(function), do: apply_one(function, function)

  defp hand_over_making_unused(nil) do
    __MODULE__.run_in_task(&start_handing_over/1, make_handing_over_making_unused())
  end

  defp hand_over_making_unused(function), do: apply_one(function, function)

  defp increment(x), do: apply_one(&(&1 + 1), x)

  defp loop(x) do
    [x]
    |> Enum.map(fn y -> loop(y) end)
    |> hd()
  end

  defp make_caller, do: fn function -> apply_one(function, 1) end

  defp make_caller_elsewhere, do: make_caller()

  defp make_counting_restart(x), do: fn _value -> counting_restart(x + 1) end

  defp make_handing_over, do: fn function -> hand_over(function) end

  defp make_handing_over_making_unused, do: fn function -> hand_over_making_unused(function) end

  defp make_kept_function_caller, do: fn x -> call_kept_function(x) end

  defp make_or_same(0), do: make_picker(2)

  defp make_or_same(x), do: x

  defp make_picker(x) do
    fn value -> if is_integer(value), do: make_or_same(x), else: apply_one(value, 0) end
  end

  defp make_restart(x), do: fn _value -> restart(x) end

  defp make_unused_capture(x) do
    _function = &enter/1

    x
  end

  defp map_each(list, function), do: Enum.map(list, function)

  defp only_zero(0), do: 0

  defp ping(x), do: apply_one(fn y -> ping(y) end, x)

  # The new value is made without a call the build runs, like x + 1: one would raise the rescued
  # refusal again before the loop goes deeper.
  defp rescued_even(x) do
    [1, 2]
    |> __MODULE__.rescuing_each(fn _value -> rescued_odd({x}) end)
    |> hd()
  end

  defp rescued_odd(x) do
    [1, 2]
    |> __MODULE__.rescuing_each(fn _value -> rescued_even({x}) end)
    |> hd()
  end

  defp restart(x) do
    [x]
    |> Enum.map(&make_restart/1)
    |> hd()
    |> apply_one(0)
  end

  defp same(x), do: x

  defp start_handing_over(function) do
    _function = make_handing_over_making_unused()

    hand_over_making_unused(function)
  end

  defp step(x), do: apply_one(&step/1, x)

  defp step_calling_kept_function(x) do
    function = &step_calling_kept_function/1
    _value = apply_one(__MODULE__.kept_from_earlier_walk(), x)

    apply_one(function, x)
  end

  defp wrap(function), do: fn x -> apply_one(function, x) end

  # Each function calls the one it wraps twice, even when the first call is refused.
  defp wrap_rescuing(function) do
    fn x ->
      [x, x]
      |> __MODULE__.rescuing_each(function)
      |> hd()
    end
  end
end
