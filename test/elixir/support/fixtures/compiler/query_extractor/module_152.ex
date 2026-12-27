# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module152 do
  # Stands for an entity type whose derived fields call the query builders of Module151 and
  # Module154. The definitions read the fields of an entity type that compiles.

  import Hologram.Query, only: [take: 2]

  alias Hologram.Entity.Derived
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module154
  alias Hologram.Test.Fixtures.Entity.Module36

  def __derived_definition__(:bound_fns_on_one_line) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.bound_fns_on_one_line()
    |> Derived.lower()
  end

  def __derived_definition__(:called_twice) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.called_twice()
    |> Derived.lower()
  end

  def __derived_definition__(:capture_ending_after_one_round) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.capture_ending_after_one_round()
    |> Derived.lower()
  end

  def __derived_definition__(:capture_ending_after_three_rounds) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.capture_ending_after_three_rounds()
    |> Derived.lower()
  end

  def __derived_definition__(:captures_on_two_lines) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.captures_on_two_lines()
    |> Derived.lower()
  end

  def __derived_definition__(:compared_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.compared_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:compared_keywords) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.compared_keywords()
    |> Derived.lower()
  end

  def __derived_definition__(:compared_maps) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.compared_maps()
    |> Derived.lower()
  end

  def __derived_definition__(:computed_module) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.computed_module()
    |> Derived.lower()
  end

  def __derived_definition__(:concatenated_keywords) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.concatenated_keywords()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_across_processes) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_across_processes()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_across_processes_with_equal_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_across_processes_with_equal_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_capture) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_capture()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_doubling) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_doubling()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_fn) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_fn()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_in_another_process) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_in_another_process()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_rescued) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_rescued()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_through_capture_written_twice) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_through_capture_written_twice()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_through_counting_capture_written_twice) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_through_counting_capture_written_twice()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_through_helper) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_through_helper()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_through_kept_function) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_through_kept_function()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_through_kept_function_with_equal_one) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_through_kept_function_with_equal_one()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_through_three_helpers) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_through_three_helpers()
    |> Derived.lower()
  end

  def __derived_definition__(:endless_through_two_helpers) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.endless_through_two_helpers()
    |> Derived.lower()
  end

  def __derived_definition__(:equal_values) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.equal_values()
    |> Derived.lower()
  end

  def __derived_definition__(:fn_made_inside_fn) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.fn_made_inside_fn()
    |> Derived.lower()
  end

  def __derived_definition__(:fn_on_two_lines) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.fn_on_two_lines()
    |> Derived.lower()
  end

  def __derived_definition__(:fns_in_fn) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.fns_in_fn()
    |> Derived.lower()
  end

  def __derived_definition__(:fns_in_two_clauses) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.fns_in_two_clauses()
    |> Derived.lower()
  end

  def __derived_definition__(:fns_on_one_line) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.fns_on_one_line()
    |> Derived.lower()
  end

  def __derived_definition__(:function_set) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.function_set()
    |> Derived.lower()
  end

  def __derived_definition__(:functions_in_guard) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.functions_in_guard()
    |> Derived.lower()
  end

  def __derived_definition__(:functions_in_guard_after_true_one) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.functions_in_guard_after_true_one()
    |> Derived.lower()
  end

  def __derived_definition__(:functions_in_guard_before_false_one) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.functions_in_guard_before_false_one()
    |> Derived.lower()
  end

  def __derived_definition__(:functions_in_guard_before_true_one) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.functions_in_guard_before_true_one()
    |> Derived.lower()
  end

  def __derived_definition__(:functions_in_keywords) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.functions_in_keywords()
    |> Derived.lower()
  end

  def __derived_definition__(:functions_tied_below_greatest) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.functions_tied_below_greatest()
    |> Derived.lower()
  end

  def __derived_definition__(:greater_function) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.greater_function()
    |> Derived.lower()
  end

  def __derived_definition__(:greatest_function) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.greatest_function()
    |> Derived.lower()
  end

  def __derived_definition__(:keeping_function) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.keeping_function()
    |> Derived.lower()
  end

  def __derived_definition__(:kept_function) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.kept_function()
    |> Derived.lower()
  end

  def __derived_definition__(:keyed_by_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.keyed_by_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:last_map_keyed_by_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.last_map_keyed_by_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:least_and_greatest_function) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.least_and_greatest_function()
    |> Derived.lower()
  end

  def __derived_definition__(:local_capture_in_own_clause) do
    Module36
    |> Derived.field([:channel, :messages])
    |> count_captures(&same/1)
    |> Derived.lower()
  end

  def __derived_definition__(:local_captures) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.local_captures()
    |> Derived.lower()
  end

  def __derived_definition__(:macro_captures) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.macro_captures()
    |> Derived.lower()
  end

  def __derived_definition__(:made_by_helper) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.made_by_helper()
    |> Derived.lower()
  end

  def __derived_definition__(:made_in_own_clause) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.made_in_own_clause(&String.length/1)
    |> Derived.lower()
  end

  def __derived_definition__(:making_picker) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.making_picker()
    |> Derived.lower()
  end

  def __derived_definition__(:map_in_guard) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.map_in_guard()
    |> Derived.lower()
  end

  def __derived_definition__(:map_keys) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.map_keys()
    |> Derived.lower()
  end

  def __derived_definition__(:merged_keywords) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.merged_keywords()
    |> Derived.lower()
  end

  def __derived_definition__(:merged_maps) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.merged_maps()
    |> Derived.lower()
  end

  def __derived_definition__(:merged_maps_keyed_by_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.merged_maps_keyed_by_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:nested_helper) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.nested_helper()
    |> Derived.lower()
  end

  def __derived_definition__(:nested_map_in_keywords) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.nested_map_in_keywords()
    |> Derived.lower()
  end

  def __derived_definition__(:nested_same_fn) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.nested_same_fn()
    |> Derived.lower()
  end

  def __derived_definition__(:nested_same_fn_alone) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.nested_same_fn_alone()
    |> Derived.lower()
  end

  def __derived_definition__(:not_a_module) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.not_a_module()
    |> Derived.lower()
  end

  def __derived_definition__(:option_with_default) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.option_with_default()
    |> Derived.lower()
  end

  def __derived_definition__(:other_arity_by_real_code) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.other_arity_by_real_code()
    |> Derived.lower()
  end

  def __derived_definition__(:other_fn_by_real_code) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.other_fn_by_real_code()
    |> Derived.lower()
  end

  def __derived_definition__(:read_module) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.read_module()
    |> Derived.lower()
  end

  def __derived_definition__(:reentered_helper) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.reentered_helper()
    |> Derived.lower()
  end

  def __derived_definition__(:reentry_ending_after_one_round) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.reentry_ending_after_one_round()
    |> Derived.lower()
  end

  def __derived_definition__(:refusal_in_capture) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.refusal_in_capture()
    |> Derived.lower()
  end

  def __derived_definition__(:refusal_in_fn) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.refusal_in_fn()
    |> Derived.lower()
  end

  def __derived_definition__(:refusal_in_fn_part_without_line) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.refusal_in_fn_part_without_line()
    |> Derived.lower()
  end

  def __derived_definition__(:refused_forty_calls_deep) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.refused_forty_calls_deep()
    |> Derived.lower()
  end

  def __derived_definition__(:reused_from_two_places) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.reused_from_two_places()
    |> Derived.lower()
  end

  def __derived_definition__(:reused_in_its_argument) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.reused_in_its_argument()
    |> Derived.lower()
  end

  def __derived_definition__(:same_capture_by_real_code) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.same_capture_by_real_code()
    |> Derived.lower()
  end

  def __derived_definition__(:same_fn_by_real_code) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.same_fn_by_real_code()
    |> Derived.lower()
  end

  def __derived_definition__(:same_fn_in_guard) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.same_fn_in_guard()
    |> Derived.lower()
  end

  def __derived_definition__(:same_fn_in_head) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.same_fn_in_head()
    |> Derived.lower()
  end

  def __derived_definition__(:same_fn_in_keys) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.same_fn_in_keys()
    |> Derived.lower()
  end

  def __derived_definition__(:same_stage_capture_by_real_code) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.same_stage_capture_by_real_code()
    |> Derived.lower()
  end

  def __derived_definition__(:size_of_list_of_maps_keyed_by_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.size_of_list_of_maps_keyed_by_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:size_of_map_keyed_by_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.size_of_map_keyed_by_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:sorted_by_erlang) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.sorted_by_erlang()
    |> Derived.lower()
  end

  def __derived_definition__(:sorted_by_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.sorted_by_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:sorted_capture_and_fn) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.sorted_capture_and_fn()
    |> Derived.lower()
  end

  def __derived_definition__(:sorted_descending) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.sorted_descending()
    |> Derived.lower()
  end

  def __derived_definition__(:sorted_equal_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.sorted_equal_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:sorted_functions) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.sorted_functions()
    |> Derived.lower()
  end

  def __derived_definition__(:sorted_stage_capture) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.sorted_stage_capture()
    |> Derived.lower()
  end

  def __derived_definition__(:sorted_tuples) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.sorted_tuples()
    |> Derived.lower()
  end

  def __derived_definition__(:stage_captures) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.stage_captures()
    |> Derived.lower()
  end

  def __derived_definition__(:undefined) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module151.undefined()
    |> Derived.lower()
  end

  def __derived_definition__(:wrapped_forty_times) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.wrapped_forty_times()
    |> Derived.lower()
  end

  def __derived_definition__(:wrapped_in_failing_task) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.wrapped_in_failing_task()
    |> Derived.lower()
  end

  def __derived_definition__(:wrapped_twice) do
    Module36
    |> Derived.field([:channel, :messages])
    |> Module154.wrapped_twice()
    |> Derived.lower()
  end

  def __derived_locations__ do
    %{
      bound_fns_on_one_line: {"lib/my_app/member.ex", 1},
      called_twice: {"lib/my_app/member.ex", 2},
      capture_ending_after_one_round: {"lib/my_app/member.ex", 3},
      capture_ending_after_three_rounds: {"lib/my_app/member.ex", 4},
      captures_on_two_lines: {"lib/my_app/member.ex", 5},
      compared_functions: {"lib/my_app/member.ex", 6},
      compared_keywords: {"lib/my_app/member.ex", 7},
      compared_maps: {"lib/my_app/member.ex", 8},
      computed_module: {"lib/my_app/member.ex", 9},
      concatenated_keywords: {"lib/my_app/member.ex", 10},
      endless_across_processes: {"lib/my_app/member.ex", 11},
      endless_across_processes_with_equal_functions: {"lib/my_app/member.ex", 12},
      endless_capture: {"lib/my_app/member.ex", 13},
      endless_doubling: {"lib/my_app/member.ex", 14},
      endless_fn: {"lib/my_app/member.ex", 15},
      endless_in_another_process: {"lib/my_app/member.ex", 16},
      endless_rescued: {"lib/my_app/member.ex", 17},
      endless_through_capture_written_twice: {"lib/my_app/member.ex", 18},
      endless_through_counting_capture_written_twice: {"lib/my_app/member.ex", 19},
      endless_through_helper: {"lib/my_app/member.ex", 20},
      endless_through_kept_function: {"lib/my_app/member.ex", 21},
      endless_through_kept_function_with_equal_one: {"lib/my_app/member.ex", 22},
      endless_through_three_helpers: {"lib/my_app/member.ex", 23},
      endless_through_two_helpers: {"lib/my_app/member.ex", 24},
      equal_values: {"lib/my_app/member.ex", 25},
      fn_made_inside_fn: {"lib/my_app/member.ex", 26},
      fn_on_two_lines: {"lib/my_app/member.ex", 27},
      fns_in_fn: {"lib/my_app/member.ex", 28},
      fns_in_two_clauses: {"lib/my_app/member.ex", 29},
      fns_on_one_line: {"lib/my_app/member.ex", 30},
      function_set: {"lib/my_app/member.ex", 31},
      functions_in_guard: {"lib/my_app/member.ex", 32},
      functions_in_guard_after_true_one: {"lib/my_app/member.ex", 33},
      functions_in_guard_before_false_one: {"lib/my_app/member.ex", 34},
      functions_in_guard_before_true_one: {"lib/my_app/member.ex", 35},
      functions_in_keywords: {"lib/my_app/member.ex", 36},
      functions_tied_below_greatest: {"lib/my_app/member.ex", 37},
      greater_function: {"lib/my_app/member.ex", 38},
      greatest_function: {"lib/my_app/member.ex", 39},
      keeping_function: {"lib/my_app/member.ex", 40},
      kept_function: {"lib/my_app/member.ex", 41},
      keyed_by_functions: {"lib/my_app/member.ex", 42},
      last_map_keyed_by_functions: {"lib/my_app/member.ex", 43},
      least_and_greatest_function: {"lib/my_app/member.ex", 44},
      local_capture_in_own_clause: {"lib/my_app/member.ex", 45},
      local_captures: {"lib/my_app/member.ex", 46},
      macro_captures: {"lib/my_app/member.ex", 47},
      made_by_helper: {"lib/my_app/member.ex", 48},
      made_in_own_clause: {"lib/my_app/member.ex", 49},
      making_picker: {"lib/my_app/member.ex", 50},
      map_in_guard: {"lib/my_app/member.ex", 51},
      map_keys: {"lib/my_app/member.ex", 52},
      merged_keywords: {"lib/my_app/member.ex", 53},
      merged_maps: {"lib/my_app/member.ex", 54},
      merged_maps_keyed_by_functions: {"lib/my_app/member.ex", 55},
      nested_helper: {"lib/my_app/member.ex", 56},
      nested_map_in_keywords: {"lib/my_app/member.ex", 57},
      nested_same_fn: {"lib/my_app/member.ex", 58},
      nested_same_fn_alone: {"lib/my_app/member.ex", 59},
      not_a_module: {"lib/my_app/member.ex", 60},
      option_with_default: {"lib/my_app/member.ex", 61},
      other_arity_by_real_code: {"lib/my_app/member.ex", 62},
      other_fn_by_real_code: {"lib/my_app/member.ex", 63},
      read_module: {"lib/my_app/member.ex", 64},
      reentered_helper: {"lib/my_app/member.ex", 65},
      reentry_ending_after_one_round: {"lib/my_app/member.ex", 66},
      refusal_in_capture: {"lib/my_app/member.ex", 67},
      refusal_in_fn: {"lib/my_app/member.ex", 68},
      refusal_in_fn_part_without_line: {"lib/my_app/member.ex", 69},
      refused_forty_calls_deep: {"lib/my_app/member.ex", 70},
      reused_from_two_places: {"lib/my_app/member.ex", 71},
      reused_in_its_argument: {"lib/my_app/member.ex", 72},
      same_capture_by_real_code: {"lib/my_app/member.ex", 73},
      same_fn_by_real_code: {"lib/my_app/member.ex", 74},
      same_fn_in_guard: {"lib/my_app/member.ex", 75},
      same_fn_in_head: {"lib/my_app/member.ex", 76},
      same_fn_in_keys: {"lib/my_app/member.ex", 77},
      same_stage_capture_by_real_code: {"lib/my_app/member.ex", 78},
      size_of_list_of_maps_keyed_by_functions: {"lib/my_app/member.ex", 79},
      size_of_map_keyed_by_functions: {"lib/my_app/member.ex", 80},
      sorted_by_erlang: {"lib/my_app/member.ex", 81},
      sorted_by_functions: {"lib/my_app/member.ex", 82},
      sorted_capture_and_fn: {"lib/my_app/member.ex", 83},
      sorted_descending: {"lib/my_app/member.ex", 84},
      sorted_equal_functions: {"lib/my_app/member.ex", 85},
      sorted_functions: {"lib/my_app/member.ex", 86},
      sorted_stage_capture: {"lib/my_app/member.ex", 87},
      sorted_tuples: {"lib/my_app/member.ex", 88},
      stage_captures: {"lib/my_app/member.ex", 89},
      undefined: {"lib/my_app/member.ex", 90},
      wrapped_forty_times: {"lib/my_app/member.ex", 91},
      wrapped_in_failing_task: {"lib/my_app/member.ex", 92},
      wrapped_twice: {"lib/my_app/member.ex", 93}
    }
  end

  def count_captures(messages, function) do
    count =
      [function, &same/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  defp same(value), do: value
end
