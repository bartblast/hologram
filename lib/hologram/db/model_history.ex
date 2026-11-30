defmodule Hologram.DB.ModelHistory do
  @moduledoc false

  # The data models the database has had: one row per model, under the hash the rows written by it
  # carry as their model_hash, holding the term that hash was made from. A row is never updated or
  # deleted, so what a hash stands for stays readable after the code that declared it is gone.

  alias Hologram.DB.Connection
  alias Hologram.DB.Mapper
  alias Hologram.DB.TermCodec
  alias Hologram.Entity.Model

  @doc """
  Returns the model recorded under the given hash, with the Hologram version that shaped its term,
  or `:error` when there is none.

  The term is in the shape that version gave it, and a later one may shape terms differently. No
  module it names has to exist.
  """
  @spec fetch_model(String.t()) ::
          {:ok, %{hologram_version: String.t(), model: %{atom => any}}} | :error
  def fetch_model(hash) do
    statement = """
    SELECT "term"::text, "hologram_version" FROM "#{Mapper.system_schema()}"."model"
    WHERE "hash" = $1
    """

    {:ok, %{rows: rows}} = Connection.query(statement, [hash])

    case rows do
      [] ->
        :error

      [[json, hologram_version]] ->
        {:ok, %{hologram_version: hologram_version, model: TermCodec.decode(json)}}
    end
  end

  @doc """
  Records the given model under its hash, as `record_model/3`.
  """
  @spec record_model(%{atom => any}, String.t()) :: :ok
  def record_model(model, hologram_version) do
    model
    |> Model.hash()
    |> record_model(model, hologram_version)
  end

  @doc """
  Records the given model under the given hash, which has to be its own, with the Hologram version
  that shaped its term - in the caller's transaction, if any. A hash already recorded is left as it
  is, the version of its first record included.

  Looked up first, so recording a model that is there already writes nothing and waits for no one.
  Two transactions recording a new one at once wait for each other: the second one's insert waits
  until the first ends.
  """
  @spec record_model(String.t(), %{atom => any}, String.t()) :: :ok
  def record_model(hash, model, hologram_version) do
    if not recorded?(hash) do
      insert_model(hash, model, hologram_version)
    end

    :ok
  end

  defp insert_model(hash, model, hologram_version) do
    statement = """
    INSERT INTO "#{Mapper.system_schema()}"."model" ("hash", "term", "hologram_version")
    VALUES ($1, $2::text::jsonb, $3)
    ON CONFLICT ("hash") DO NOTHING
    """

    params = [hash, TermCodec.encode(model), hologram_version]
    {:ok, _result} = Connection.query(statement, params)
  end

  defp recorded?(hash) do
    statement = """
    SELECT EXISTS (SELECT FROM "#{Mapper.system_schema()}"."model" WHERE "hash" = $1)
    """

    {:ok, %{rows: [[recorded?]]}} = Connection.query(statement, [hash])

    recorded?
  end
end
