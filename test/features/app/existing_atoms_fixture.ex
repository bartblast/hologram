# The existing atoms page looks up the names of this module and its functions. Only the code of that
# page may name them, and server_label/0 only its server code, otherwise the scenarios silently stop
# testing the lookup.
defmodule HologramFeatureTests.ExistingAtomsFixture do
  def client_label, do: "client"

  def server_label, do: "server"
end
