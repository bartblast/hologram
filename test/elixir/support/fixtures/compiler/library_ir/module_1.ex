# credo:disable-for-this-file Credo.Check.Readability.Specs
# credo:disable-for-this-file Credo.Check.Refactor.Apply
defmodule Hologram.Test.Fixtures.Compiler.LibraryIR.Module1 do
  alias Hologram.Test.Fixtures.Compiler.LibraryIR.Module2

  # The kept_* functions hold what can give the call graph an edge, and the dropped_* ones don't. The
  # fixture's code is read, never run.

  defmacro dropped_macro(module), do: Macro.escape({Module2, module})

  def dropped_call_of_named_module(arg), do: Module2.build(arg)

  def dropped_call_with_no_args(module), do: module.build()

  def dropped_capture_of_named_module, do: &Module2.build/1

  def dropped_comparison(arg), do: arg == 1

  def dropped_field(map), do: map.field

  def dropped_local_call(arg), do: dropped_field(arg)

  def dropped_param(Module2), do: :ok

  def dropped_plain_atoms(arg), do: {:ok, :restart, nil, arg}

  def dropped_struct, do: %Module2{field: 1}

  def dropped_struct_pattern(arg) do
    case arg do
      %Module2{field: field} -> field
    end
  end

  def dropped_struct_update(%Module2{} = struct), do: %Module2{struct | field: 2}

  # Kept by their names alone.
  def impl_for(_term), do: nil
  def struct_impl_for(_struct), do: nil

  def kept_alias, do: [Module2]

  def kept_alias_in_cond_condition(arg) do
    cond do
      dropped_comparison(Module2) -> arg
      dropped_comparison(arg) -> 1
      true -> nil
    end
  end

  def kept_alias_in_struct, do: %Module2{field: [Module2]}

  def kept_apply(module, args), do: apply(module, :build, args)

  def kept_apply_of_function(fun, args), do: apply(fun, args)

  def kept_call_in_anonymous_function(module), do: fn arg -> module.build(arg) end

  def kept_call_in_module_of_call(module, arg), do: module.build(arg).field

  def kept_call_on_variable_module(module, arg), do: module.build(arg)

  def kept_capture_on_variable_module(module), do: &module.build/1

  # The child's start function can have any name.
  def kept_child_spec_tuple(arg),
    do: {:my_id, {:my_server, :run, [arg]}, :permanent, 5000, :worker, []}

  def kept_guard(arg) when arg == Module2, do: :ok

  def kept_make_fun(module), do: :erlang.make_fun(module, :build, 1)

  def kept_mfa_runner(arg), do: :proc_lib.spawn(:my_module, :build, [arg])

  def kept_reflection_call(module), do: module.__changeset__()

  def kept_reflection_dot(module), do: module.__changeset__

  def kept_server_start(arg), do: :gen_server.start_link(:my_server, arg, [])

  def kept_start_function(arg), do: {:my_server, :start_link, [arg]}

  def kept_start_key(start), do: %{id: 1, start: start}

  def kept_switch_tuple, do: {:change_callback_module, :my_server}
end
