defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module1 do
  @spec named_formatter(any) :: no_return
  def named_formatter(value) do
    :erlang.error(:badarg, [value], error_info: %{module: :my_formatter_module, function: :fmt})
  end

  @spec runtime_map_formatter(any) :: no_return
  def runtime_map_formatter(value) do
    :erlang.error(:badarg, [value],
      error_info: %{cause: value, module: :my_formatter_module, function: :fmt}
    )
  end

  @spec default_formatter(any) :: no_return
  def default_formatter(value) do
    :erlang.error(:badarg, [value], error_info: %{})
  end
end
