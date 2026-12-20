defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module3 do
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module1
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module2

  @spec literal_struct() :: struct
  def literal_struct, do: %Module2{value: 1}

  @spec built_struct(any) :: struct
  def built_struct(value), do: %Module2{value: value}

  @spec alias_argument(any) :: any
  def alias_argument(value), do: :erlang.put(Module2, value)

  @spec case_over_aliases(module) :: integer
  def case_over_aliases(module) do
    case module do
      Module1 -> 1
      Module2 -> 2
      _other -> 3
    end
  end

  @spec tagged_tuple(any) :: any
  def tagged_tuple({Module1, value}), do: value

  @spec own_module() :: module
  def own_module, do: __MODULE__
end
