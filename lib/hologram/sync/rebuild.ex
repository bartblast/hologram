defmodule Hologram.Sync.Rebuild do
  @moduledoc false

  # The rebuilds of the browsers' local databases, started with the `:rebuild_local_databases` key
  # of the `:sync` config. The marker row counts them, and a boot with the option on starts one
  # when the boot before it, on any node, had it off.
  #
  # A node goes by the count it read when its database part (Hologram.DB) last started, not by the
  # one in the database now. That is at its boot, and again after a crash of Hologram.DB. A node
  # booted before the option was turned on can run the code the rebuild repairs, so reading the
  # live count for each stream there would rebuild browsers with that code and mark them as
  # rebuilt.

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper

  @seq_key {__MODULE__, :seq}

  @doc """
  Records the configured option in the marker row, as a one-shot supervision child after the schema
  is in place, and returns :ignore (no process stays running). Starts a rebuild when the option is
  on and the previous boot had it off, and caches the number of the last rebuild started (see
  `seq/0`). A failed query fails the boot loudly.
  """
  @spec at_boot() :: :ignore
  def at_boot do
    # The marker's own columns, not a read of the table it updates: nodes booting together wait for
    # each other on the row's lock, and each then sees what the one before it wrote, so they start
    # one rebuild between them.
    statement = """
    UPDATE "#{Mapper.system_schema()}"."database"
    SET "local_database_rebuild_seq" = "local_database_rebuild_seq" +
          CASE WHEN $1 AND NOT "local_database_rebuild_enabled" THEN 1 ELSE 0 END,
        "local_database_rebuild_enabled" = $1
    RETURNING "local_database_rebuild_seq"
    """

    %Postgrex.Result{rows: [[seq]]} = Connection.query!(statement, [enabled?()])

    put_seq(seq)

    :ignore
  end

  @doc """
  Returns whether the `:rebuild_local_databases` key of the `:sync` config is on, false when it is
  not configured. Anything but a boolean raises.
  """
  @spec enabled?() :: boolean
  def enabled? do
    configured =
      :hologram
      |> Application.get_env(:sync, [])
      |> Keyword.get(:rebuild_local_databases)

    case configured do
      nil ->
        false

      enabled when is_boolean(enabled) ->
        enabled

      other ->
        raise ArgumentError,
              "config :hologram, :sync, rebuild_local_databases: expects a boolean, " <>
                "got: #{inspect(other)}"
    end
  end

  @doc """
  Caches the given number as the one of the last rebuild started (see `seq/0`).
  """
  @spec put_seq(non_neg_integer) :: :ok
  def put_seq(seq), do: :persistent_term.put(@seq_key, seq)

  @doc """
  Returns the number of the last rebuild started when this node's database part last started, 0
  when there was none or the boot step never ran.
  """
  @spec seq() :: non_neg_integer
  def seq, do: :persistent_term.get(@seq_key, 0)
end
