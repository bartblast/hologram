defmodule HologramFeatureTests.AwaitingStructFixture do
  defstruct [:task]
end

defimpl String.Chars, for: HologramFeatureTests.AwaitingStructFixture do
  def to_string(data), do: Task.await(data.task)
end
