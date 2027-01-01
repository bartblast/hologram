defmodule Hologram.Sync.Carry do
  @moduledoc false

  # What a page's own render resolved - its rows, and the counts nothing but a number came back
  # for - gathered as it renders and handed to the client with the page.
  #
  # What it buys: from the first client render, every derived field holding a query answers from
  # the client's own database rather than from a value the server passed down - no second
  # evaluation path, no swap when the stream finishes filling. The two executors agreeing is what
  # makes that first render match the HTML the server sent.
  #
  # Rows are spelled the way a frame spells them, so the client reads them through the same
  # ingest as everything else. What arrives this way is applied INSERT-ONLY there: what a page
  # carries can be older than what the client already holds - a page rendered at one moment can
  # land after the stream delivered a later change to the same row - and overwriting would put
  # back a value nothing would correct. That holds for a row filed after the client read its store.
  # One filed before is settled by the store read: the page's copy stays when the tab leads from the
  # stored place and that place isn't past the point the render read at, nor of a later rebuild than
  # the render's node knew, unless a queued batch of the browser moves a counter of a row the store
  # holds. So it does in any tab when the stored copy is known to have been read no later than the
  # page's, under the same rules. Otherwise the stored copy goes over it, less the values the page is
  # known to have newer (see `LocalDatabase.restore` in local_database.mjs). Over a page's copy that
  # stays, the client doesn't add the queued moves the page or the row's revisions say it includes
  # (see `Batches.landIncluded` in batches.mjs).
  #
  # Gathered in the process dictionary rather than threaded through the render: what a render
  # resolved is ambient to it, the way the acting user is, and the alternative is a new argument
  # on every render function. Both are request-scoped and neither outlives the response.

  alias Hologram.DB.Codec
  alias Hologram.DB.QueryCache
  alias Hologram.Entity
  alias Hologram.Entity.Derived
  alias Hologram.Entity.NotIncluded
  alias Hologram.Query
  alias Hologram.Query.Window
  alias Hologram.Sync.FinalSeq
  alias Hologram.Sync.Frame

  @typedoc """
  Values of derived fields by entity type, as the client names it, row id and field name, each
  spelled as an attribute of its type is on the wire.
  """
  @type stated_values :: %{String.t() => %{any => %{atom => any}}}

  @key {__MODULE__, :entities}
  @answers_key {__MODULE__, :answers}
  @count_types_key {__MODULE__, :count_types}
  @counts_key {__MODULE__, :counts}
  @grant_scopes_key {__MODULE__, :grant_scopes}
  @lazy_keys_key {__MODULE__, :lazy_keys}
  @lazy_values_key {__MODULE__, :lazy_values}
  @read_key {__MODULE__, :read}

  # The largest integer a JavaScript Number holds exactly, Number.MAX_SAFE_INTEGER.
  @max_safe_integer 9_007_199_254_740_991

  @doc """
  Clears what a previous render gathered and returns :ok.

  A render ends by taking what it gathered, so this is what covers the render that does not end -
  one that raises leaves its rows behind, and the process serving the next request would hand
  them to a page they never belonged to.
  """
  @spec start() :: :ok
  def start do
    Process.delete(@key)
    Process.delete(@answers_key)
    Process.delete(@count_types_key)
    Process.delete(@counts_key)
    Process.delete(@lazy_keys_key)
    Process.delete(@lazy_values_key)
    Process.delete(@read_key)

    # Armed rather than cleared: a permission check outside a render finds no set here and
    # records nothing, which is what keeps the trusted paths (commands, mix tasks, IEx) free of
    # this entirely.
    Process.put(@grant_scopes_key, MapSet.new())

    :ok
  end

  @doc """
  Records the ids of the rows the given result of the given normalized query term holds, in its
  order, when the query reads eager entity types only, and returns :ok. A query reading a lazy type
  is recorded by `collect_lazy_key/2` instead.

  The client answers an eager query from every row it holds, and the ones its store brings back can
  be stale: a row deleted or changed out of the query while the browser was away. The page says
  nothing about a row it leaves out, so the client can't tell such a row from one no query of the
  page asked about. The ids tell it.

  The key is the query's spelling alone, as a lazy query's is. A count has no rows, and its number is
  carried by `collect_count/4`, so it records nothing. Neither does a term spelled as unknown - a
  trusted one, or one with a source - since the client never runs one.
  """
  @spec collect_answer(Query.t(), [struct] | struct | integer | nil) :: :ok
  def collect_answer(%Query{cardinality: cardinality, source: nil, trust: false} = term, result)
      when cardinality != :count do
    if not reads_lazy_type?(term) do
      Process.put(@answers_key, Map.put(gathered_answers(), spell_query(term), root_ids(result)))
    end

    :ok
  end

  def collect_answer(_term, _result), do: :ok

  @doc """
  Records the given count under the key naming the derived field that answered it.

  A counting query answers with a number and no rows, so nothing about it can be re-derived from
  the rows a page carries - the client is told the number itself, and holds it until its own database is
  complete enough to count.

  The key names the component, the derived field and the normalized query term it ran, spelled the
  way the client spells its own (see `spell_query/1`). The query holds every value it reads, so a
  changed value is a changed key, and the client never shows this number for a query the server
  didn't count. Two instances of one component running one query share a key, and the number.

  The entity types the count reads are recorded under the same key (see
  `Hologram.Query.Window.entity_types/1`), spelled as the client names a type: the client counts for
  itself once it holds every row of each of them it may see.
  """
  @spec collect_count(module, atom, Query.t(), integer) :: :ok
  def collect_count(module, name, term, count) do
    key = count_key(module, name, term)

    # The key spells the whole query, so a key already recorded reads the same types.
    count_types =
      @count_types_key
      |> Process.get(%{})
      |> Map.put_new_lazy(key, fn ->
        term
        |> Window.entity_types()
        |> Enum.map(&Codec.encode_enum_value/1)
      end)

    Process.put(@counts_key, Map.put(gathered_counts(), key, count))
    Process.put(@count_types_key, count_types)

    :ok
  end

  @doc """
  Records the key of the given normalized query term when it reads a lazy entity type, with the
  ids of the rows the given result of it holds, and returns :ok. A query reading only eager types
  records nothing.

  A lazy type's rows reach the client only through the queries reading them, so the client can't
  tell a complete answer from part of one by the rows it holds. What it is told is which queries
  this render answered in full, and with which rows: until its own subscription to one is ready,
  the rows the render carried for it, in the order the render read them, are the whole answer.
  Other rows the client holds may match the query too and shift its window, so the answer is
  those rows, not the query run again over what the client holds. A count has no rows behind it,
  so it records nil - its number is carried beside it (see `collect_count/4`).

  The key is the query's spelling alone (see `spell_query/1`), without the component or the field
  running it, so two fields running one query share it. A term spelled as unknown - a trusted one,
  or one with a source - is never one the client subscribes to, so it records nothing.
  """
  @spec collect_lazy_key(Query.t(), [struct] | struct | integer | nil) :: :ok
  def collect_lazy_key(%Query{source: nil, trust: false} = term, result) do
    if reads_lazy_type?(term) do
      Process.put(
        @lazy_keys_key,
        Map.put(gathered_lazy_keys(), spell_query(term), root_ids(result))
      )
    end

    :ok
  end

  def collect_lazy_key(_term, _result), do: :ok

  @doc """
  Records the values the given result of the given normalized query term holds of the derived fields
  the server states to the client (see `Hologram.Entity.Derived.stated_field?/2`), under the query's
  spelling, and returns :ok. They are the values of the rows it returns and of the ones embedded
  under them, grouped as `stated_values/1` groups them.

  The result is the one read with what `Hologram.Query.Window.embed/2` embeds, before what the
  query didn't ask for is taken out of it.

  A result holding no such value records nothing, and neither does a term spelled as unknown, as in
  `collect_lazy_key/2`.
  """
  @spec collect_lazy_values(Query.t(), [struct] | struct | integer | nil) :: :ok
  def collect_lazy_values(%Query{source: nil, trust: false} = term, result) do
    values = stated_values(result)

    if values != %{} do
      Process.put(@lazy_values_key, Map.put(gathered_lazy_values(), spell_query(term), values))
    end

    :ok
  end

  def collect_lazy_values(_term, _result), do: :ok

  @doc """
  Records that a permission check asked the grant store about the given user and scope, and
  returns :ok. Recording only happens while a render is gathering - outside one this is a no-op,
  so the trusted paths that check permissions without rendering pay nothing.

  A check asks whether a grant EXISTS - it reads no rows, so there is nothing for the entity
  collector to gather. What is kept is the question, which is what the rows answering it are
  looked up by when the render ends.
  """
  @spec record_grant_scope(String.t() | nil, tuple | atom) :: :ok
  def record_grant_scope(user_id, scope) do
    case Process.get(@grant_scopes_key) do
      nil ->
        :ok

      scopes ->
        Process.put(@grant_scopes_key, MapSet.put(scopes, {user_id, scope}))

        :ok
    end
  end

  @doc """
  Records the entities the given query result holds - the rows themselves and everything they
  embed, however deep.

  A row reached more than once - in several places of one result, or by several results - is
  recorded once, carrying every relationship any of its copies included.

  A result that is a count rather than rows holds no entity and records nothing.
  """
  @spec collect(any) :: :ok
  def collect(result) do
    collected =
      result
      |> entities()
      |> Enum.reduce(gathered(), fn entity, acc ->
        Map.update(acc, key(entity), entity, &Entity.merge_copies(&1, entity))
      end)

    Process.put(@key, collected)

    # Kept apart from the rows, since a query that found nothing still answered for its user.
    Process.put(@read_key, true)

    :ok
  end

  @doc """
  Clears the rows gathered so far and returns :ok, for a read outside a render, whose process no
  render clears: a read that raised leaves its rows behind for the next one.
  """
  @spec discard() :: :ok
  def discard do
    Process.delete(@key)

    :ok
  end

  @doc """
  Returns the rows gathered so far, grouped the way a frame groups them - by op, then by entity
  type - and clears what was gathered.

  Nothing gathered answers with an empty map rather than an empty put, since a page whose props
  read no rows has nothing to say rather than something empty to say. Each row carries the server's
  verdicts for the given user, the render's, as a frame's put does (see
  `Hologram.Sync.Frame.row_verdicts/2`). Under a pin a doubt replaced partway through (see
  `Hologram.Sync.FinalSeq.dropped?/0`), each row goes without its sequence numbers, shown or hidden.
  """
  @spec take(Hologram.Server.identity_id() | nil) :: %{
          optional(:put_entity) => %{String.t() => list(map)}
        }
  def take(actor_user_id) do
    gathered = Map.values(gathered())
    entities = if FinalSeq.dropped?(), do: Enum.map(gathered, &without_numbers/1), else: gathered

    Process.delete(@key)

    if entities == [] do
      %{}
    else
      %{put_entity: group(entities, actor_user_id)}
    end
  end

  @doc """
  Returns whether a render is gathering what the client takes in, which only `start/0` turns on.
  """
  @spec active?() :: boolean
  def active?, do: Process.get(@grant_scopes_key) != nil

  @doc """
  Returns whether the render has read anything since `start/0`: a query's rows, even none, a
  count or a permission check.
  """
  @spec read?() :: boolean
  def read? do
    grant_scopes = Process.get(@grant_scopes_key, MapSet.new())

    Process.get(@read_key, false) or gathered_counts() != %{} or MapSet.size(grant_scopes) > 0
  end

  @doc """
  Returns the keys of the eager queries gathered so far, each with the ids of the rows the render
  answered it with, in order, and clears what was gathered (see `collect_answer/2`).
  """
  @spec take_answers() :: %{String.t() => [any]}
  def take_answers do
    answers = gathered_answers()

    Process.delete(@answers_key)

    answers
  end

  @doc """
  Returns the entity types each count gathered so far reads, keyed as the counts are (see
  `collect_count/4`), and clears what was gathered.
  """
  @spec take_count_types() :: %{String.t() => [String.t()]}
  def take_count_types do
    count_types = Process.get(@count_types_key, %{})

    Process.delete(@count_types_key)

    count_types
  end

  @doc """
  Returns the counts gathered so far, keyed by derived field, and clears what was gathered.
  """
  @spec take_counts() :: %{String.t() => integer}
  def take_counts do
    counts = gathered_counts()

    Process.delete(@counts_key)

    counts
  end

  @doc """
  Returns the keys of the lazy queries gathered so far, each with the ids of the rows the render
  answered it with, in order, or nil for a count, and clears what was gathered (see
  `collect_lazy_key/2`).
  """
  @spec take_lazy_keys() :: %{String.t() => [any] | nil}
  def take_lazy_keys do
    keys = gathered_lazy_keys()

    Process.delete(@lazy_keys_key)

    keys
  end

  @doc """
  Returns the values of derived fields gathered so far, keyed by the spelling of the query whose
  result held them, and clears what was gathered (see `collect_lazy_values/2`).
  """
  @spec take_lazy_values() :: %{String.t() => stated_values}
  def take_lazy_values do
    values = gathered_lazy_values()

    Process.delete(@lazy_values_key)

    values
  end

  @doc """
  Returns the {user id, scope} pairs the render's permission checks asked about, and clears them.
  """
  @spec take_grant_scopes() :: MapSet.t({String.t() | nil, tuple | atom})
  def take_grant_scopes do
    scopes = Process.get(@grant_scopes_key, MapSet.new())

    Process.delete(@grant_scopes_key)

    scopes
  end

  # The entities the given query result holds - the rows themselves and everything they embed, however
  # deep, one reached more than once as often as it is reached. A count holds none.
  @doc false
  @spec entities(any) :: [struct]
  def entities(%NotIncluded{}), do: []

  def entities(nil), do: []

  def entities(results) when is_list(results), do: Enum.flat_map(results, &entities/1)

  def entities(%entity_type{} = entity) do
    embedded =
      entity_type
      |> Entity.includable_names()
      |> Enum.flat_map(&entities(Map.fetch!(entity, &1)))

    [entity | embedded]
  end

  def entities(_count), do: []

  # The ids of the rows a query's result holds at its top level, in its order: a set's rows, the
  # one row, or none. A count holds no rows.
  @doc false
  @spec root_ids([struct] | struct | integer | nil) :: [any] | nil
  def root_ids(result) when is_integer(result), do: nil

  def root_ids(nil), do: []

  def root_ids(results) when is_list(results), do: Enum.map(results, & &1.id)

  def root_ids(%{id: id}), do: [id]

  # Spells the given normalized query term as text, the way the client spells its own normalized
  # term of the same query (QuerySpelling.spell in query_spelling.mjs), so an answer the server
  # carries can be looked up by the query that gave it. The query holds every value it reads, so a
  # changed value is a changed spelling.
  #
  # The two terms aren't one shape, so neither is spelled as it stands. What's spelled is what both
  # hold: the term's fields but its source and trust, which a client term doesn't have, and every
  # value as the client holds it - an enum and a date as their wire text, and a boolean as its
  # text too, since an enum may declare true and the client holds that as a string. The attribute
  # a value is compared with tells what it is, so nothing two values spell alike can be confused.
  #
  # A filter is spelled with its clauses sorted by their spelling, all the way down, rather than
  # in the order the normalizer put them in: the two tiers' normalizers sort by different keys. A
  # number whole and within a JavaScript Number's exact range is spelled as an integer, since the
  # client holds 3 and 3.0 as one Number, any other float by its bits, and an integer past that
  # range in full, as the client spells the BigInt it holds one as.
  #
  # Every way the two could still differ has to make the spellings differ, never agree: a count
  # whose key misses is counted on the client, one whose key hits wrongly shows a number for
  # another query. So a shape this doesn't know is spelled by inspect/1 behind a mark the client
  # never writes. So is a term the client can't hold at all: a trusted one, whose answer reads past
  # the policies, and one with a source, which only an entity's derived field reads.
  @doc false
  @spec spell_query(Query.t()) :: String.t()
  def spell_query(%Query{source: nil, trust: false} = term) do
    spell_object([
      {"cardinality", spell_value(term.cardinality)},
      {"entity", spell_value(term.entity)},
      {"filter", spell_clauses(term.filter)},
      {"include", spell_include(term.include)},
      {"skip", spell_value(term.skip)},
      {"sort", spell_sort(term.sort)},
      {"take", spell_value(term.take)}
    ])
  end

  def spell_query(term), do: spell_unknown(term)

  # The values the given query result holds of the derived fields the server states to the client, on
  # the rows themselves and everything they embed. A row's field has one value however often the row is
  # reached, so the path to the row is no part of what it's filed under. A copy of a row read without
  # the field adds nothing.
  @doc false
  @spec stated_values(any) :: stated_values
  def stated_values(result) do
    result
    |> entities()
    |> Enum.group_by(fn %entity_type{} -> entity_type end)
    |> Enum.flat_map(fn {entity_type, rows} ->
      fields = stated_fields(entity_type, rows)

      for row <- rows,
          {name, type} <- fields,
          holds_value?(row, name) do
        value =
          row
          |> Map.fetch!(name)
          |> Codec.encode_wire(type)

        {Codec.encode_enum_value(entity_type), row.id, name, value}
      end
    end)
    |> Enum.reduce(%{}, fn {type_name, id, name, value}, acc ->
      path = [Access.key(type_name, %{}), Access.key(id, %{}), name]

      put_in(acc, path, value)
    end)
  end

  # WARNING: must match the client's DataLayer.#carriedCount (data_layer.mjs).
  defp count_key(module, name, term) do
    "#{inspect(module)}/#{name}/#{spell_query(term)}"
  end

  defp gathered, do: Process.get(@key, %{})

  defp gathered_answers, do: Process.get(@answers_key, %{})

  defp gathered_counts, do: Process.get(@counts_key, %{})

  defp gathered_lazy_keys, do: Process.get(@lazy_keys_key, %{})

  defp gathered_lazy_values, do: Process.get(@lazy_values_key, %{})

  # Ordered by id within each type, so that one render's rows are spelled the same way twice -
  # what a map hands its values over in follows the hashes of the keys.
  defp group(entities, actor_user_id) do
    entities
    |> Enum.group_by(&Codec.encode_enum_value(&1.__struct__))
    |> Map.new(fn {type_name, rows} ->
      {type_name,
       rows
       |> Enum.sort_by(& &1.id)
       |> Enum.map(&Frame.put_entity(&1, Frame.row_verdicts(actor_user_id, &1)).data)}
    end)
  end

  # A row read before the render's limit was doubted can hold numbers of the server as it was
  # before, while the page names no digest, so the browser couldn't tell them from numbers of the
  # server it holds the digest of. With none, the stream sends the row whole again (see
  # `Hologram.Sync.Pot`).
  defp without_numbers(entity) do
    %{
      entity
      | __meta__: %{entity.__meta__ | waiting: %{}},
        server_created_seq: nil,
        server_updated_seq: nil
    }
  end

  # Whether the given row was read with a value of the given derived field, nil included.
  defp holds_value?(row, name), do: not match?(%NotIncluded{}, Map.fetch!(row, name))

  # One row can be reached from several props, and the same row twice is the same row - what
  # tells two apart is the pair of what they are and which one they are.
  defp key(%entity_type{id: id}), do: {entity_type, id}

  defp reads_lazy_type?(term) do
    term
    |> Window.entity_types()
    |> Enum.any?(&QueryCache.lazy?/1)
  end

  defp spell_alternatives(alternatives) do
    spelled_alternatives =
      alternatives
      |> Enum.map(&spell_clauses/1)
      |> Enum.sort()
      |> Enum.join(",")

    spell_object([{"or", "[#{spelled_alternatives}]"}])
  end

  defp spell_clause({:or, alternatives}) when is_list(alternatives) do
    if List.improper?(alternatives) do
      spell_unknown(alternatives)
    else
      spell_alternatives(alternatives)
    end
  end

  defp spell_clause({quantifier, {source, clauses}}) when quantifier in [:all, :any, :none] do
    spell_object([
      {"filter", spell_clauses(clauses)},
      {"quantifier", spell_value(quantifier)},
      {"source", spell_value(source)}
    ])
  end

  defp spell_clause({name, operator, operand}) when is_atom(operator) do
    "[#{spell_value(name)},#{spell_value(operator)},#{spell_value(operand)}]"
  end

  defp spell_clause(clause), do: spell_unknown(clause)

  defp spell_clause_list(clauses) do
    spelled_clauses =
      clauses
      |> Enum.map(&spell_clause/1)
      |> Enum.sort()
      |> Enum.join(",")

    "[#{spelled_clauses}]"
  end

  # WARNING: must match the client's QuerySpelling.#spellClauses (query_spelling.mjs).
  defp spell_clauses(clauses) when is_list(clauses) do
    if List.improper?(clauses) do
      spell_unknown(clauses)
    else
      spell_clause_list(clauses)
    end
  end

  defp spell_clauses(clauses), do: spell_unknown(clauses)

  defp spell_include(include) when is_map(include) and not is_struct(include) do
    names = Map.keys(include)

    if Enum.all?(names, &is_atom/1) do
      include
      |> Enum.map(fn
        {name, nil} -> {Atom.to_string(name), "null"}
        {name, sub_term} -> {Atom.to_string(name), spell_query(sub_term)}
      end)
      |> spell_object()
    else
      spell_unknown(include)
    end
  end

  defp spell_include(include), do: spell_unknown(include)

  # WARNING: must match the client's QuerySpelling.#spellNumber (query_spelling.mjs).
  defp spell_number(number) when is_integer(number), do: Integer.to_string(number)

  defp spell_number(number) when is_float(number) do
    if number == Float.round(number) and abs(number) <= @max_safe_integer do
      number
      |> trunc()
      |> Integer.to_string()
    else
      <<bits::binary-size(8)>> = <<number::float-64>>

      "float:#{Base.encode16(bits, case: :lower)}"
    end
  end

  # The members are named by plain strings, so they are sorted as they are written, and quoted the
  # way a string value is.
  #
  # WARNING: must match the client's QuerySpelling.#spellObject (query_spelling.mjs).
  defp spell_object(members) do
    spelled_members =
      members
      |> Enum.sort_by(fn {key, _spelled_value} -> key end)
      |> Enum.map_join(",", fn {key, spelled_value} -> "#{spell_string(key)}:#{spelled_value}" end)

    "{#{spelled_members}}"
  end

  defp spell_sort(sort) when is_list(sort) do
    if List.improper?(sort) do
      spell_unknown(sort)
    else
      spell_sort_entries(sort)
    end
  end

  defp spell_sort(sort), do: spell_unknown(sort)

  defp spell_sort_entries(sort) do
    spelled_entries =
      Enum.map_join(sort, ",", fn
        {name, direction} -> "[#{spell_value(name)},#{spell_value(direction)}]"
        entry -> spell_unknown(entry)
      end)

    "[#{spelled_entries}]"
  end

  # Only the quote and the backslash are escaped, which is all it takes to tell where a string
  # ends. The key travels in the page's JSON, which escapes everything else.
  #
  # WARNING: must match the client's QuerySpelling.#spellString (query_spelling.mjs).
  defp spell_string(text) do
    escaped =
      text
      |> String.replace("\\", "\\\\")
      |> String.replace("\"", "\\\"")

    ~s("#{escaped}")
  end

  # Never what the client spells: what it spells starts with a quote, a bracket, a brace, a digit,
  # a minus, `float:`, `null` or the exclamation mark it marks its own unknown shapes with.
  defp spell_unknown(term), do: "?" <> inspect(term, limit: :infinity, printable_limit: :infinity)

  # A value as the client holds it once its stage has unboxed it (see Model.unbox in model.mjs),
  # read off the value's shape: a value has the shape of its attribute's type, since the stages
  # refuse one that doesn't. A name, a path and a quantifier's source are atoms and lists of them,
  # spelled as the client's strings and arrays of them.
  #
  # WARNING: must match the client's QuerySpelling.#spellValue (query_spelling.mjs).
  defp spell_value(nil), do: "null"

  defp spell_value(boolean) when is_boolean(boolean), do: spell_string(Atom.to_string(boolean))

  defp spell_value(atom) when is_atom(atom), do: spell_string(Codec.encode_enum_value(atom))

  defp spell_value(number) when is_number(number), do: spell_number(number)

  defp spell_value(text) when is_binary(text), do: spell_string(text)

  defp spell_value(%Date{} = date), do: spell_string(Codec.encode_json(date, :date))

  defp spell_value(%DateTime{} = datetime),
    do: spell_string(Codec.encode_json(datetime, :datetime))

  defp spell_value(%Time{} = time), do: spell_string(Codec.encode_json(time, :time))

  defp spell_value(list) when is_list(list) do
    if List.improper?(list) do
      spell_unknown(list)
    else
      "[#{Enum.map_join(list, ",", &spell_value/1)}]"
    end
  end

  defp spell_value({:attribute, name}), do: spell_object([{"attribute", spell_value(name)}])

  defp spell_value({:outer, levels, name}) when is_integer(levels) do
    spell_object([{"name", spell_value(name)}, {"outer", spell_number(levels)}])
  end

  defp spell_value(value), do: spell_unknown(value)

  # Asked only about the fields a row holds a value of, since most results hold none.
  defp stated_fields(entity_type, rows) do
    for {name, type, _opts} <- entity_type.__derived__(),
        Enum.any?(rows, &holds_value?(&1, name)),
        Derived.stated_field?(entity_type, name),
        do: {name, type}
  end
end
