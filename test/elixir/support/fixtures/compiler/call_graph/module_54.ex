# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module54 do
  alias Hologram.Realtime
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module53

  def notify, do: Realtime.broadcast_action(:room_a, :receive, held: %Module53{})
end
