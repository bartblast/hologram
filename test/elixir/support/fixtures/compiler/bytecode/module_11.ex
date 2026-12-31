defmodule Hologram.Test.Fixtures.Compiler.Bytecode.Module11 do
  # Functions whose names differ only in the @async at the end, called in each way.

  @spec foo(integer) :: {atom, integer}
  def foo(x), do: {:foo, x}

  @spec unquote(:foo@async)(integer) :: {atom, integer}
  # credo:disable-for-next-line Credo.Check.Readability.Specs
  def unquote(:foo@async)(x), do: {:foo@async, x}

  @spec call_captured(integer) :: [{atom, integer}]
  def call_captured(x) do
    [
      call(&foo/1, x),
      call(&unquote(:foo@async)(&1), x),
      call(&__MODULE__.foo/1, x),
      call(&(__MODULE__.unquote(:foo@async) / 1), x)
    ]
  end

  @spec call_local(integer) :: [{atom, integer}]
  def call_local(x), do: [foo(x), unquote(:foo@async)(x)]

  @spec call_remote(integer) :: [{atom, integer}]
  def call_remote(x), do: [__MODULE__.foo(x), __MODULE__.unquote(:foo@async)(x)]

  defp call(fun, x), do: fun.(x)
end
