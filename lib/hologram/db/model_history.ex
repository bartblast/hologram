defmodule Hologram.DB.ModelHistory do
  @moduledoc false

  # The data models the database has had: one row per model, under the digest the rows written by it
  # carry as their model_digest, holding the term that digest was made from. A row is never updated
  # or deleted, so what a digest stands for stays readable after the code that declared it is gone.
  #
  # And the migrations that took it from one model to the next, as they were when they ran (see
  # `Hologram.Migrator.record_applied/4`).

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.Entity.Model
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.Serializer

  @doc """
  Returns the migrations recorded as applied, ordered by version, each with its ops, the text of its
  file - nil when the migration carried none (see `Hologram.Migration`) - the Hologram version that
  shaped the ops, the time it was applied and the digest of the model it produced.

  The ops are in the shape that version gave them, and a later one may shape ops differently. A regex
  in an op comes back as the tuple it's stored as (see
  `Hologram.Runtime.Serializer.serialize_for_storage!/1`). No module an op names has to exist.
  """
  @spec fetch_migrations() ::
          list(%{
            applied_at: DateTime.t(),
            hologram_version: String.t(),
            model_digest: String.t(),
            ops: list(%{atom => any}),
            source: String.t() | nil,
            version: String.t()
          })
  def fetch_migrations do
    statement = """
    SELECT "version", "applied_at", "hologram_version", "model_digest", "ops"::text, "source"
    FROM "#{Mapper.system_schema()}"."migration"
    ORDER BY "version"
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [version, applied_at, hologram_version, model_digest, json, source] ->
      %{
        applied_at: applied_at,
        hologram_version: hologram_version,
        model_digest: model_digest,
        ops: Deserializer.deserialize_stored(json),
        source: source,
        version: version
      }
    end)
  end

  @doc """
  Returns the model recorded under the given digest, with the Hologram version that shaped its term,
  or `:error` when there is none.

  The term is in the shape that version gave it, and a later one may shape terms differently. No
  module it names has to exist.
  """
  @spec fetch_model(String.t()) ::
          {:ok, %{hologram_version: String.t(), model: %{atom => any}}} | :error
  def fetch_model(digest) do
    statement = """
    SELECT "term"::text, "hologram_version" FROM "#{Mapper.system_schema()}"."model"
    WHERE "digest" = $1
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [digest])

    case rows do
      [] ->
        :error

      [[json, hologram_version]] ->
        {:ok, %{hologram_version: hologram_version, model: Deserializer.deserialize_stored(json)}}
    end
  end

  @doc """
  Records the given model under its digest, as `record_model/3`.
  """
  @spec record_model(%{atom => any}, String.t()) :: :ok
  def record_model(model, hologram_version) do
    model
    |> Model.digest()
    |> record_model(model, hologram_version)
  end

  @doc """
  Records the given model under the given digest, which has to be its own, with the Hologram version
  that shaped its term - in the caller's transaction, if any. A digest already recorded is left as
  it is, the version of its first record included.

  Looked up first, so recording a model that is there already writes nothing and waits for no one.
  Two transactions recording a new one at once wait for each other: the second one's insert waits
  until the first ends.
  """
  @spec record_model(String.t(), %{atom => any}, String.t()) :: :ok
  def record_model(digest, model, hologram_version) do
    if not recorded?(digest) do
      insert_model(digest, model, hologram_version)
    end

    :ok
  end

  defp insert_model(digest, model, hologram_version) do
    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."model" ("digest", "term", "hologram_version")
    VALUES ($1, $2::text::jsonb, $3)
    ON CONFLICT ("digest") DO NOTHING
    """

    params = [digest, Serializer.serialize_for_storage!(model), hologram_version]
    {:ok, _result} = Connection.query(statement, params)
  end

  defp recorded?(digest) do
    statement = """
    SELECT EXISTS (SELECT FROM "#{Mapper.system_schema()}"."model" WHERE "digest" = $1)
    """

    {:ok, %{rows: [[recorded?]]}} = Connection.query(statement, [digest])

    recorded?
  end
end
