defmodule Hologram.Sync.Subscription do
  @moduledoc false

  # A lazy query a browser subscribes to: one reading an entity type with `sync_mode: :lazy`, whose
  # rows reach the browser only through the queries reading them.
  #
  # A browser never sends a query, which could ask anything. It names the derived field that ran it,
  # with the values of the field's arguments, and the server has the field's own function build the
  # query again and checks it as a render does, so what is read is always a query of the app's code,
  # read through the rules for the session's user. For a browser built against an older model, that
  # query is widened to what it means there, by the app's own migrations (see
  # `Hologram.Sync.Lens.Term.widen/2`).

  alias Hologram.Auth.Context
  alias Hologram.Component.Derived
  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.QueryCache
  alias Hologram.DB.QueryRunner
  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Query.Window
  alias Hologram.Reflection
  alias Hologram.Sync.Carry
  alias Hologram.Sync.Lens
  alias Hologram.WriteBatch.Record

  # How Postgres codes an error in the values a statement was given.
  @data_exception_class "22"

  @doc """
  Returns the component or page module and the derived field with the given names, or
  `{:refused, :stale}` when this build has none. The names come from a client, so no atom is made of
  them.
  """
  @spec find_field(String.t(), String.t()) :: {:ok, {module, atom}} | {:refused, :stale}
  def find_field(module_name, field_name) do
    with {:ok, module} <- find_module(module_name),
         {:ok, entry} <- find_entry(module, field_name) do
      {:ok, {module, entry.name}}
    end
  end

  @doc """
  Returns whether the given read term (see `read_term/2`) answers with a set of rows, each judged and
  placed by its own columns alone, so a change to other rows can neither make a row answer it nor
  stop it: a term with no window, reading no rows beside the ones answering it, filtered by columns
  and sorted by declared attributes and the id.
  """
  @spec own_columns?(Query.t()) :: boolean
  def own_columns?(%Query{cardinality: :set, include: include, skip: nil, take: nil} = term)
      when include == %{} do
    attributes = names(term.entity.__attributes__())
    system_attributes = names(term.entity.__system_attributes__())
    columns = attributes ++ system_attributes ++ reference_names(term.entity)
    references = Stage.predicate_references(term.filter)

    Stage.relationship_chains(term.filter) == [] and
      Enum.all?(references, fn {relationships, name} ->
        relationships == [] and name in columns
      end) and
      Enum.all?(term.sort, fn {name, _direction} -> name == :id or name in attributes end)
  end

  def own_columns?(_term), do: false

  @doc """
  Reads the given read term (see `read_term/2`) as the given user may read it, with the highest
  sequence number at which the given replica has had a batch confirmed, both read in one snapshot,
  as `Hologram.Sync.Fill.read/4` reads a type's rows.

  Given the lens of a browser built against an older model, reads past the rows it is kept from (see
  `Hologram.Sync.Lens.Reader.read/4`), in the same snapshot.

  Returns `{:refused, :raised}` when the query's values are ones the database can't take.
  """
  @spec read(Query.t(), Hologram.Server.identity_id() | nil, String.t() | nil, Lens.t() | nil) ::
          {:ok, list(struct) | struct | integer | nil, non_neg_integer | nil}
          | {:refused, :raised}
  def read(read_term, actor_user_id, replica_id, lens \\ nil) do
    {:ok, read} =
      Connection.snapshot(fn -> read_now(read_term, actor_user_id, replica_id, lens) end)

    read
  rescue
    DBConnection.EncodeError -> {:refused, :raised}
    error in Postgrex.Error -> refuse_data_exception(error, __STACKTRACE__)
  end

  @doc """
  Reads what `read/4` reads in whatever transaction the caller is in, as
  `Hologram.Sync.Fill.read_now/4` reads what `Hologram.Sync.Fill.read/4` does, raising for values the
  database can't take.
  """
  @spec read_now(
          Query.t(),
          Hologram.Server.identity_id() | nil,
          String.t() | nil,
          Lens.t() | nil
        ) :: {:ok, list(struct) | struct | integer | nil, non_neg_integer | nil}
  def read_now(read_term, actor_user_id, replica_id, lens \\ nil) do
    applied_seq = replica_id && Record.highest_confirmed_seq(replica_id)

    # Sync sends every number as stored (see `Hologram.Sync.Fill.read_now/4`).
    run = &QueryRunner.run_policied(&1, DB.mapping(), actor_user_id, raw: true)

    result =
      if lens, do: Lens.Reader.read(lens, read_term, actor_user_id, run), else: run.(read_term)

    {:ok, result, applied_seq}
  end

  @doc """
  Returns the term read for the given query term: the rows the browser needs to answer the query on
  its own are read with the ones answering it (see `Hologram.Query.Window.embed/2`). A count is read
  as it is, since the browser is told the number.

  A browser built against an older model, which a lens is given for, computes its derived fields by
  its own definitions, and those can differ from the current ones. So it's read the rows they are all
  computed from, and no values of them (see `Hologram.Query.Window.embed_rows/2`).
  """
  @spec read_term(Query.t(), Lens.t() | nil) :: Query.t()
  def read_term(term, lens \\ nil)

  def read_term(%Query{cardinality: :count} = term, _lens), do: term

  def read_term(term, nil), do: Window.embed(term, QueryCache.permission_checking?())

  def read_term(term, _lens), do: Window.embed_rows(term, QueryCache.permission_checking?())

  @doc """
  Returns the normalized term of the lazy query with the given key (see
  `Hologram.Sync.Carry.spell_query/1`), built again by the given derived field of the given component
  or page module, given the values of its function's arguments, or why it is refused:

    * `:raised` - the field's function raised, or its query is one a render raises for.

    * `:stale` - this build doesn't answer the key with that field: it has no such module, field or
      arity, or the field's function answers with something other than a lazy query with that key,
      over the given synced types.

  Runs the field's function as the given user, the way a render of that user's does, once its
  declared type is one a query can answer: a set of an entity type, one row of it, or a count. The
  module and the field are named by strings, which come from a client, so no atom is made of them.

  Options:

    * `:actor_user_id` - the user the field's function runs as, nil for none.

    * `:lens` - how the browser is served when it was built against an older model, resolved (see
      `Hologram.Sync.Lens.resolve/2`), or nil, the default. Its key and the arguments are in that
      model's names, while the term returned is in the current ones. The function runs for each
      reading of the arguments (see `Hologram.Sync.Lens.Args.candidates/2`) until one gives a query
      with that key, and the refusal is the first reading's when none does. The key is only compared.
      The term returned is the function's own, widened to what it means in that model (see
      `Hologram.Sync.Lens.Term.widen/2`), so its own key can be another. It can still mean other rows
      than the browser's only within the known limits of `Hologram.Sync.Lens.Term.to_old/2`.

    * `:synced_types` - the entity types the browser syncs, by their current names.

  Raises Hologram.StaleDataModelError while the data model is held, when the field's function reads
  it.
  """
  @spec rebuild(String.t(), String.t(), String.t(), any, keyword) ::
          {:ok, Query.t()} | {:refused, :raised | :stale}
  def rebuild(key, module_name, field_name, args, opts) do
    with {:ok, module} <- find_module(module_name),
         {:ok, entry} <- find_entry(module, field_name),
         :ok <- check_declared_type(entry),
         :ok <- check_arity(entry, args),
         {:ok, term} <- find_term(key, entry, module, args, opts),
         :ok <- check_types(term, Keyword.fetch!(opts, :synced_types)) do
      {:ok, term}
    end
  end

  @doc """
  Returns the given read term asked only about the rows with the given ids.
  """
  @spec restrict(Query.t(), list(String.t())) :: Query.t()
  def restrict(read_term, ids) do
    read_term
    |> Stage.filter(id: {:in, ids})
    |> Stage.normalize()
  end

  # What a field's function raises, throws or exits with is the app's own: it runs on what a client
  # sent, and mustn't take the session down with it.
  defp build_term(entry, module, args, actor_user_id) do
    case Context.with_actor(actor_user_id, fn -> Derived.query_term!(entry, module, args) end) do
      %Query{source: nil, trust: false} = term -> {:ok, term}
      _other -> {:refused, :stale}
    end
  rescue
    error in Hologram.StaleDataModelError -> reraise error, __STACKTRACE__
    _error -> {:refused, :raised}
  catch
    _kind, _value -> {:refused, :raised}
  end

  defp check_arity(entry, args) do
    if is_list(args) and not List.improper?(args) and length(entry.args) == length(args),
      do: :ok,
      else: {:refused, :stale}
  end

  # Before the field's function runs: the arguments come from a client, and a field no query can
  # answer, one computing a value, must not run on those.
  defp check_declared_type(entry) do
    if query_type?(entry.type), do: :ok, else: {:refused, :stale}
  end

  defp check_key(term, key, lens) do
    with {:ok, spelled_term} <- client_term(term, lens),
         ^key <- Carry.spell_query(spelled_term) do
      :ok
    else
      _other -> {:refused, :stale}
    end
  end

  defp check_types(term, synced_types) do
    types = Window.entity_types(term)
    lazy? = Enum.any?(types, &Reflection.lazy_entity?/1)

    if lazy? and types -- synced_types == [], do: :ok, else: {:refused, :stale}
  end

  # The term in the names the browser spells its key in.
  defp client_term(term, nil), do: {:ok, term}

  defp client_term(term, lens), do: Lens.Term.to_old(lens, term)

  defp find_entry(module, field_name) do
    case Enum.find(module.__derived__(), &(Atom.to_string(&1.name) == field_name)) do
      nil -> {:refused, :stale}
      entry -> {:ok, entry}
    end
  end

  defp find_module(module_name) when is_binary(module_name) do
    module = Module.safe_concat([module_name])

    if Reflection.component?(module) or Reflection.page?(module),
      do: {:ok, module},
      else: {:refused, :stale}
  rescue
    # No atom spells the name, so no module has it.
    _error in [ArgumentError, SystemLimitError] -> {:refused, :stale}
  end

  defp find_module(_module_name), do: {:refused, :stale}

  # The term to run for the given key, which one of the readings of the arguments has to give.
  defp find_term(key, entry, module, args, opts) do
    actor_user_id = Keyword.fetch!(opts, :actor_user_id)
    lens = Keyword.get(opts, :lens)

    args
    |> readings(lens)
    |> Enum.reduce_while(nil, fn reading, first_refusal ->
      with {:ok, term} <- build_term(entry, module, reading, actor_user_id),
           :ok <- check_key(term, key, lens) do
        {:halt, {:ok, widened_term(term, lens)}}
      else
        refusal -> {:cont, first_refusal || refusal}
      end
    end)
  end

  defp names(definitions), do: Enum.map(definitions, fn {name, _type, _opts} -> name end)

  # The types a query answers with: a set of rows, a count, or one row.
  defp query_type?(:integer), do: true

  defp query_type?([type]), do: Reflection.entity?(type)

  defp query_type?(type), do: Reflection.entity?(type)

  # The lists of arguments the given ones can stand for, at least one.
  defp readings(args, nil), do: [args]

  defp readings(args, lens), do: Lens.Args.candidates(lens, args)

  defp reference_names(entity_type) do
    for {name, type, _opts} <- entity_type.__relationships__(), not is_list(type) do
      String.to_existing_atom("#{name}_id")
    end
  end

  # A statement refused for the values it was given, which came from the client. Any other error is
  # the database's, which the session ends with as it does when a fill's read fails.
  defp refuse_data_exception(
         %Postgrex.Error{postgres: %{pg_code: @data_exception_class <> _subclass}},
         _stacktrace
       ),
       do: {:refused, :raised}

  defp refuse_data_exception(error, stacktrace), do: reraise(error, stacktrace)

  defp widened_term(term, nil), do: term

  defp widened_term(term, lens), do: Lens.Term.widen(lens, term)
end
