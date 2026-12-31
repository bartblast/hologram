# The IO page prints it as the message of a warning.
defmodule HologramFeatureTests.WaitingStructFixture do
  defstruct name: "fixture"
end

# The message comes from another process, since one that's already there is read without a wait.
defimpl String.Chars, for: HologramFeatureTests.WaitingStructFixture do
  def to_string(data) do
    owner = self()
    ref = make_ref()
    spawn(fn -> send(owner, {ref, "waited(#{data.name})"}) end)

    receive do
      {^ref, text} -> text
    end
  end
end
