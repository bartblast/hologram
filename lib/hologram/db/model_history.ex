defmodule Hologram.DB.ModelHistory do
  @moduledoc false

  # The data models the database has had: one row per model, with its digest and the term the digest
  # was made from as its definition. The oplog names the model a row was written under by the model's
  # ID, as its data_model_id, and the other tables by the digest, as their data_model_digest. A model's
  # row is never updated or deleted, so what an ID or a digest stands for stays readable after the code
  # that declared the model is gone.
  #
  # And the migrations that took it from one model to the next, as they were when they ran (see
  # `Hologram.Migrator.record_applied/4`).

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.Entity.Model
  alias Hologram.Runtime.Deserializer
  alias Hologram.Runtime.Serializer

  @doc """
  Returns the digest of a data model as text from the bytes the system tables keep it as.
  """
  @spec decode_digest(binary) :: String.t()
  def decode_digest(bytes), do: Base.encode16(bytes, case: :lower)

  @doc """
  Returns the version of a migration as text from the number the migration table keeps it as.

  The text is the 17 digits the migration's file is named with, so the leading zeros the number
  lacks are put back.
  """
  @spec decode_version(non_neg_integer) :: String.t()
  def decode_version(number) do
    number
    |> Integer.to_string()
    |> String.pad_leading(17, "0")
  end

  @doc """
  Returns the bytes the system tables keep the given digest of a data model as.

  Raises ArgumentError for text that isn't lowercase hex.
  """
  @spec encode_digest(String.t()) :: binary
  def encode_digest(digest), do: Base.decode16!(digest, case: :lower)

  @doc """
  Returns the number the migration table keeps the given version of a migration as.
  """
  @spec encode_version(String.t()) :: non_neg_integer
  def encode_version(version), do: String.to_integer(version)

  @doc """
  Returns the migrations recorded as applied, ordered by version, each with its ops, the text of its
  file - nil when the migration carried none (see `Hologram.Migration`) - the Hologram version that
  shaped the ops, the time it was applied and the digest of the data model it produced.

  The ops are in the shape that version gave them, and a later one may shape ops differently. A regex
  in an op comes back as the tuple it's stored as (see
  `Hologram.Runtime.Serializer.serialize_for_storage!/1`). No module an op names has to exist.
  """
  @spec fetch_migrations() ::
          list(%{
            applied_at: DateTime.t(),
            data_model_digest: String.t(),
            hologram_version: String.t(),
            ops: list(%{atom => any}),
            source_code: String.t() | nil,
            version: String.t()
          })
  def fetch_migrations do
    statement = """
    SELECT "version", "applied_at", "data_model_digest", "hologram_version", "ops"::text,
      "source_code"
    FROM "#{Mapper.system_schema()}"."migration"
    ORDER BY "version"
    """

    {:ok, %{rows: rows}} = Connection.query(statement)

    Enum.map(rows, fn [version, applied_at, digest, hologram_version, json, source_code] ->
      %{
        applied_at: applied_at,
        data_model_digest: decode_digest(digest),
        hologram_version: hologram_version,
        ops: Deserializer.deserialize_stored(json),
        source_code: source_code,
        version: decode_version(version)
      }
    end)
  end

  @doc """
  Returns the model recorded under the given digest, with the Hologram version that shaped its term,
  or `:error` when there is none.

  The term is in the shape that version gave it, and a later one may shape terms differently. No
  module it names has to exist.

  Raises ArgumentError for a digest that isn't lowercase hex.
  """
  @spec fetch_model(String.t()) ::
          {:ok, %{hologram_version: String.t(), model: %{atom => any}}} | :error
  def fetch_model(digest) do
    statement = """
    SELECT "definition"::text, "hologram_version" FROM "#{Mapper.system_schema()}"."data_model"
    WHERE "digest" = $1
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [encode_digest(digest)])

    case rows do
      [] ->
        :error

      [[json, hologram_version]] ->
        {:ok, %{hologram_version: hologram_version, model: Deserializer.deserialize_stored(json)}}
    end
  end

  @doc """
  Returns the ID of the model recorded under the given digest, or nil when there is none.

  Raises ArgumentError for a digest that isn't lowercase hex.
  """
  @spec model_id(String.t()) :: pos_integer | nil
  def model_id(digest) do
    statement = """
    SELECT "id" FROM "#{Mapper.system_schema()}"."data_model" WHERE "digest" = $1
    """

    %{rows: rows} = Connection.query!(statement, [encode_digest(digest)])

    case rows do
      [] -> nil
      [[id]] -> id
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
  that shaped its term and the current time - in the caller's transaction, if any. A digest already
  recorded is left as it is, the version and the time of its first record included.

  Looked up first, so recording a model that is there already writes nothing and waits for no one.
  Two transactions recording a new one at once wait for each other: the second one's insert waits
  until the first ends.
  """
  @spec record_model(String.t(), %{atom => any}, String.t()) :: :ok
  def record_model(digest, model, hologram_version) do
    if model_id(digest) == nil do
      insert_model(digest, model, hologram_version)
    end

    :ok
  end

  defp insert_model(digest, model, hologram_version) do
    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."data_model"
      ("digest", "recorded_at", "hologram_version", "definition")
    VALUES ($1, $2, $3, $4::text::jsonb)
    ON CONFLICT ("digest") DO NOTHING
    """

    params = [
      encode_digest(digest),
      DateTime.utc_now(:microsecond),
      hologram_version,
      Serializer.serialize_for_storage!(model)
    ]

    Connection.query!(statement, params)
  end
end
