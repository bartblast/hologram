defmodule HologramPagesBenchmark.Database do
  @moduledoc false

  # Hologram never creates the database at boot (mix holo.db.reset does), and a prod boot without one
  # fails, so the server's alias creates it first (see mix.exs). Like the sync benchmark's
  # Peer.ensure_database!.

  alias Hologram.DB.Config
  alias Hologram.DB.Mapper

  @doc """
  Creates the configured database when the server has none yet, and returns :ok.
  """
  @spec ensure! :: :ok
  def ensure! do
    {:ok, _apps} = Application.ensure_all_started(:postgrex)

    database = Keyword.fetch!(Config.connection_opts(), :database)

    # Never retried, so a server that is down fails at the first query, not after the backoff.
    {:ok, conn} =
      [database: "postgres"]
      |> Config.connection_opts()
      |> Keyword.merge(backoff_type: :stop, sync_connect: true)
      |> Postgrex.start_link()

    %{rows: rows} =
      Postgrex.query!(conn, "SELECT 1 FROM pg_database WHERE datname = $1", [database])

    if rows == [] do
      # CREATE DATABASE takes no parameters, so the name goes in as a quoted identifier. From
      # template0, the only template that can be copied with another encoding than its own, since
      # Hologram takes only a UTF8 database.
      Postgrex.query!(
        conn,
        "CREATE DATABASE #{Mapper.quote_identifier(database)} TEMPLATE template0 ENCODING 'UTF8'",
        []
      )
    end

    GenServer.stop(conn)
  end
end
