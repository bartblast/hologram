# Broadcasts a schema and an exception referenced by no other app code, and whatever schema struct it
# is given. The module is compiled into the app, but it must be invoked only from test code, never
# from client-reachable code or from init/3 or command/3, otherwise pages can hold the fixtures
# without a broadcast and the scenarios silently stop testing the schemas' chunks.
defmodule HologramFeatureTests.SchemaBroadcaster do
  alias Hologram.Realtime
  alias HologramFeatureTests.BroadcastExceptionFixture
  alias HologramFeatureTests.BroadcastSchemaFixture

  def broadcast_exception(channel) do
    error = %BroadcastExceptionFixture{schema_module: BroadcastSchemaFixture}

    Realtime.broadcast_action(channel, :put_error, error: error)
  end

  def broadcast_given_struct(channel, struct) do
    Realtime.broadcast_action(channel, :put_schema_struct, struct: struct)
  end

  def broadcast_schema_module(channel) do
    Realtime.broadcast_action(channel, :put_schema_module, module: BroadcastSchemaFixture)
  end

  def broadcast_schema_struct(channel) do
    Realtime.broadcast_action(channel, :put_schema_struct, struct: %BroadcastSchemaFixture{})
  end
end
