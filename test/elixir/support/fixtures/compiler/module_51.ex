defmodule Hologram.Test.Fixtures.Compiler.Module51 do
  @spec my_fun(:queue.queue()) :: :empty | {:value, any}
  def my_fun(queue), do: :queue.peek(queue)
end
