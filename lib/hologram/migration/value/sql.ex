defmodule Hologram.Migration.Value.SQL do
  @moduledoc false

  # Renders a resolved backfill to an SQL expression over the row aliased "$r0", through a mapping
  # of the schema at the op. It has its own walk rather than the query compiler's because it reads
  # a point in a migration's history, not the compiled entity modules. What each word means comes
  # from Hologram.DB.WordSQL.

  alias Hologram.DB.Codec
  alias Hologram.DB.Mapper
  alias Hologram.DB.Oplog
  alias Hologram.DB.QueryCompiler
  alias Hologram.DB.Revisions
  alias Hologram.DB.WordSQL
  alias Hologram.Migration.Value
  alias Hologram.Migration.Value.Resolver

  @plain_sql_types %{
    boolean: "boolean",
    date: "date",
    datetime: "timestamptz",
    float: "float8",
    id: "uuid",
    integer: "int8",
    string: "text",
    time: "time",
    uuid: "uuid"
  }

  # No edit changes these, so a value made from one is as old as a constant.
  @fixed_columns ["created_at", "id", "server_created_at", "server_created_seq"]

  @typedoc """
  When what a value is made from last changed: the SQL of the revision of each field it reads, which is
  NULL only for `most_common` over no rows, and `:migration` when it also reads what has no revision to
  tell. A constant has none.
  """
  @type times :: list(String.t() | :migration)

  @doc """
  Returns the SQL expression of the given resolved backfill for the given target member of the
  given entity type, the joins it reads through, and the parameters it binds, in order. An enum of
  another attribute is cast to the target's type, since each enum attribute has a PostgreSQL type
  of its own.

  The rows pointing at this one are aggregated once and joined. A reference column has no index of
  its own, so a subquery per row would scan the related table once for each row.
  """
  @spec render(
          %{term: Resolver.resolved(), type: Resolver.type()},
          module,
          %{module => %{atom => any}},
          Resolver.target()
        ) :: {String.t(), String.t(), list}
  def render(%{term: term, type: type}, entity_type, mapping, target) do
    {[sql], joins, params} = render_terms([term], entity_type, mapping)

    {cast_to_target(sql, type, entity_type, mapping, target), joins, params}
  end

  @doc """
  Returns the SQL expression of each column the given created rows hold, beside the name of the
  target's column it goes into, with the joins they all read through and the parameters they bind,
  in order. They're read over one row of the given entity type, so a word several of them use joins
  once and the parameters are numbered across them. A statement binding the parameters has to use
  every expression.
  """
  @spec render_created(Value.created_rows(), module, %{module => %{atom => any}}) ::
          {list({String.t(), String.t()}), String.t(), list}
  def render_created(%{columns: columns, target: target}, entity_type, mapping) do
    {sqls, joins, params} =
      columns
      |> Enum.map(& &1.value.term)
      |> render_terms(entity_type, mapping)

    values =
      Enum.zip_with(columns, sqls, fn %{kind: kind, member: {name, type, _opts}, value: value},
                                      sql ->
        column = member_column!(mapping, target, {kind, name})
        member_target = %{kind: kind, name: name, type: type}

        {column.name, cast_to_target(sql, value.type, target, mapping, member_target)}
      end)

    {values, joins, params}
  end

  @doc """
  Returns the times the given resolved backfill gives the member it fills, read over the row `render/4`
  reads, and the joins they're read through.

  Only the row's own fields and references count, so a value read through a path is as new as the
  reference the path starts with. An older write is saved in the member only when it sets one of those.
  And a late delete of the row has to be newer than all its revisions, so with a time from elsewhere it
  would be dropped though nobody changed the row since. The cost is that an older batch changing both the
  reference and a field behind it that's gone now can win over a newer change of that field.

  The exception is a backfill that's only `most_common` over the rows pointing at this one. Its value is
  as new as the newest of their fields and references, since an older write of those is saved in the
  member. One inside a larger expression is never followed there, so it has no time.
  """
  @spec render_times(
          %{required(:term) => Resolver.resolved(), optional(atom) => any},
          module,
          %{module => %{atom => any}}
        ) :: {list(String.t()), String.t()}
  def render_times(%{term: term}, entity_type, mapping) do
    {[times], joins} = terms_times([term], entity_type, mapping, own_only: true)

    {Enum.reject(times, &(&1 == :migration)), joins}
  end

  @doc """
  Returns the times of each column the given created rows hold, by the name of the target's column, and
  the joins they're all read through.

  No late write can be a delete of a row made here, so unlike in `render_times/3` a value has the times
  of all it's made from. One read through a path is as new as the newest of its field and of the
  references leading there. How long a row has been in a to-many, or in a count, has no revision.
  """
  @spec render_created_times(Value.created_rows(), module, %{module => %{atom => any}}) ::
          {%{String.t() => times}, String.t()}
  def render_created_times(%{columns: columns, target: target}, entity_type, mapping) do
    {times, joins} =
      columns
      |> Enum.map(& &1.value.term)
      |> terms_times(entity_type, mapping, own_only: false)

    by_column =
      columns
      |> Enum.zip(times)
      |> Map.new(fn {%{kind: kind, member: {name, _type, _opts}}, column_times} ->
        {member_column!(mapping, target, {kind, name}).name, column_times}
      end)

    {by_column, joins}
  end

  @doc """
  Returns the times the link gets in a row none is created for, since every given value is nil there. An
  older write of one of the values is judged by them. They're the times of the given values, with only
  the row's own fields and references counting, as in `render_times/3`, so they need no joins.
  """
  @spec render_skipped_times(Value.created_rows(), module, %{module => %{atom => any}}) ::
          list(String.t())
  def render_skipped_times(%{columns: columns}, entity_type, mapping) do
    {times, ""} =
      columns
      |> Enum.filter(& &1.given)
      |> Enum.map(& &1.value.term)
      |> Enum.reject(&referencing?/1)
      |> terms_times(entity_type, mapping, own_only: true)

    times
    |> List.flatten()
    |> Enum.uniq()
    |> Enum.reject(&(&1 == :migration))
  end

  @doc """
  Returns the SQL of the revision the given column of the row under the given quoted alias gets from the
  given times, the newest of them, or NULL where the one it has stays. An update's own newer revision
  stays. So does created_at, which a column no update set has, where no field read was set by one either.
  """
  @spec filled_revision_sql(String.t(), String.t(), list(String.t())) :: String.t()
  def filled_revision_sql(row, column, [_time | _times] = times) do
    listed = ~s|(#{row}."$revisions"->>#{revision_key(column)})::int8|

    "NULLIF(#{newest_sql([listed | times])}, #{revision_sql(row, column)})"
  end

  @doc """
  Returns what a statement setting the given column of the row under the given quoted alias adds to its
  `SET` to store the column's revision, see `filled_revision_sql/3`. Returns an empty string when there
  are no times.
  """
  @spec set_revision_sql(String.t(), String.t(), list(String.t())) :: String.t()
  def set_revision_sql(_row, _column, []), do: ""

  def set_revision_sql(row, column, times) do
    revision = revision_object(column, filled_revision_sql(row, column, times))

    ~s/, "$revisions" = #{row}."$revisions" || jsonb_strip_nulls(#{revision})/
  end

  @doc """
  Returns the statement inserting the given rendered created rows into the table of the given target
  entry of the mapping, with the parameters it binds. It makes one row for each row of the given
  relation, whose source_id names the row of the source table it's read from and whose id is its
  own.

  A row is stored as a normal create stores it: both pairs of timestamps hold the given moment,
  both sequence numbers hold one serial of the row's own. A field made from others has the newest of
  its given times as its revision, or the source row's created_at when nothing it's made from gives one.
  No other field, given or not, has a revision listed, so it has the row's created_at. The companions
  are left NULL.
  """
  @spec insert_statement(
          String.t(),
          %{atom => any},
          {list({String.t(), String.t()}), String.t(), list},
          String.t(),
          %{times: {%{String.t() => times}, String.t()}, written_at: DateTime.t()}
        ) :: {String.t(), list}
  def insert_statement(source_table, entry, {values, joins, params}, relation, written) do
    %{times: {times, time_joins}, written_at: written_at} = written
    value_sqls = Map.new(values)
    written_at_slot = "$#{length(params) + 1}::timestamptz"

    copied =
      for {name, [_time | _rest] = column_times} <- Enum.sort(times), do: {name, column_times}

    revisions_sql = inserted_revisions_sql(copied, DateTime.to_unix(written_at, :microsecond))

    inserted =
      for column <- entry.columns,
          sql = inserted_sql(column, value_sqls, written_at_slot, revisions_sql),
          do: {Mapper.quote_identifier(column.name), sql}

    column_list = Enum.map_join(inserted, ", ", &elem(&1, 0))
    select_list = Enum.map_join(inserted, ", ", &elem(&1, 1))

    # Materialized, so a join reading the rows again doesn't take their serials again, and sorted,
    # so the serials go out in the source rows' order whichever order the join takes.
    statement =
      ~s|WITH "$new" AS MATERIALIZED (SELECT "source_id", "id", #{Oplog.next_seq_sql()} AS "n" | <>
        ~s|FROM (SELECT "source_id", "id" FROM #{relation} ORDER BY "source_id" OFFSET 0) | <>
        ~s|AS "$sorted") INSERT INTO #{qualified_table(entry.table)} (#{column_list}) | <>
        ~s|SELECT #{select_list} FROM #{qualified_table(source_table)} AS "$r0" | <>
        ~s|JOIN "$new" ON "$new"."source_id" = "$r0"."id"| <>
        Enum.map_join([joins, time_joins], &if(&1 == "", do: "", else: " #{&1}"))

    {statement, Enum.concat(params, [written_at])}
  end

  @doc """
  Returns the statement writing the given rendered backfill into the given column of the given
  table. A backfill with joins reads the row through a self-join, since an `UPDATE` can't join its
  own target. With `nulls_only: true` it writes only the rows holding NULL, and with
  `returning: true` it returns the ids it wrote.

  With `:times`, as `render_times/3` gives them, it also stores the column's revision, see
  `set_revision_sql/3`.
  """
  @spec fill_statement(String.t(), String.t(), {String.t(), String.t(), list}, keyword) ::
          String.t()
  def fill_statement(table, column, {fragment, joins, _params}, opts \\ []) do
    source = qualified_table(table)
    quoted = Mapper.quote_identifier(column)
    target = if joins == "", do: ~s("$r0"), else: ~s("$u")
    filter = if opts[:nulls_only], do: "#{target}.#{quoted} IS NULL"
    returning = if opts[:returning], do: ~s| RETURNING #{target}."id"|, else: ""

    {times, time_joins} = Keyword.get(opts, :times, {[], ""})

    update =
      ~s|UPDATE #{source} AS #{target} SET #{quoted} = #{fragment}| <>
        set_revision_sql(target, column, times)

    statement =
      if joins == "" do
        update <> if(filter, do: " WHERE #{filter}", else: "")
      else
        and_filter = if filter, do: " AND #{filter}", else: ""
        and_joins = if time_joins == "", do: "", else: " #{time_joins}"

        update <>
          ~s| FROM #{source} AS "$r0" #{joins}#{and_joins} WHERE "$u"."id" = "$r0"."id"#{and_filter}|
      end

    statement <> returning
  end

  @doc """
  Returns the statement counting the keys of the given unique index columns that would repeat once
  the NULLs of the given column, one of them, take the given rendered expression and its joins,
  reading the row as "$r0". Only keys holding a row the fill writes count, and only the rows
  holding a value in each of the given not-null columns, as `Hologram.DB.DDL.not_null_columns/1`
  gives them for the index - the filled column read after the fill.
  """
  @spec filled_repeat_statement(
          String.t(),
          list(String.t()),
          String.t(),
          list(String.t()),
          String.t(),
          String.t()
        ) :: String.t()
  def filled_repeat_statement(table, columns, filled_column, not_null_columns, fragment, joins) do
    keys =
      columns
      |> Enum.with_index()
      |> Enum.map(fn {column, index} ->
        read = ~s("$r0".#{Mapper.quote_identifier(column)})
        expression = if column == filled_column, do: "COALESCE(#{read}, #{fragment})", else: read

        {column, expression, ~s("$k#{index}")}
      end)

    selected =
      Enum.map_join(keys, ", ", fn {_column, expression, key} -> "#{expression} AS #{key}" end)

    grouped = Enum.map_join(keys, ", ", &elem(&1, 2))

    not_null =
      case for {column, _expression, key} <- keys, column in not_null_columns, do: key do
        [] -> ""
        not_null_keys -> " WHERE " <> Enum.map_join(not_null_keys, " AND ", &"#{&1} IS NOT NULL")
      end

    filled = ~s("$r0".#{Mapper.quote_identifier(filled_column)} IS NULL)
    source = ~s("#{Mapper.data_schema()}".#{Mapper.quote_identifier(table)})

    ~s|SELECT COUNT(*) FROM (SELECT 1 FROM (SELECT #{selected}, #{filled} AS "$filled" | <>
      ~s|FROM #{source} AS "$r0" #{joins}) AS "$keys"#{not_null} GROUP BY #{grouped} | <>
      ~s|HAVING COUNT(*) > 1 AND COUNT(*) FILTER (WHERE "$filled") > 0) AS duplicates|
  end

  @doc """
  Returns what the given resolved backfill needs its enum types to accept, as pairs of a type name
  and a value: each literal, and every value of another attribute's enum it copies into the
  target's type. PostgreSQL refuses a value in the transaction that added it to its type.
  """
  @spec enum_uses(
          %{term: Resolver.resolved(), type: Resolver.type()},
          module,
          %{module => %{atom => any}},
          Resolver.target()
        ) :: list({String.t(), String.t()})
  def enum_uses(%{term: term, type: type}, entity_type, mapping, target) do
    literals =
      for {:value, value, {:enum, owner, name, _values}} <- subterms(term) do
        {member_column!(mapping, owner, {:attribute, name}).sql_type, Codec.encode(value, :enum)}
      end

    literals ++ copied_enum_values(type, entity_type, mapping, target)
  end

  @doc """
  Returns the names of the tables the given resolved backfill reads beside the row it fills, each
  once, through the given mapping of the schema at the op. The table of the row itself is among
  them only when the backfill reads other rows of it. An Elixir fn reads only the row.
  """
  @spec read_tables(
          %{required(:term) => Resolver.resolved(), optional(atom) => any},
          module,
          %{module => %{atom => any}}
        ) :: list(String.t())
  def read_tables(%{term: term}, entity_type, mapping) do
    scope = %{depth: 0, entity: entity_type, mapping: mapping}

    term
    |> subterms()
    |> Enum.flat_map(&term_tables(&1, scope))
    |> Enum.uniq()
  end

  @doc """
  Returns the sort key columns the given resolved backfill orders by, in the form the companion
  fill takes, each once however many of its words order by it.
  """
  @spec sort_keys(
          %{required(:term) => Resolver.resolved(), optional(atom) => any},
          module,
          %{module => %{atom => any}}
        ) :: list(%{op: :add_column, table: String.t(), column: String.t()})
  def sort_keys(%{term: term}, entity_type, mapping) do
    scope = %{depth: 0, entity: entity_type, mapping: mapping}

    for {:most_common, set, attribute, _type, _ranks} <- subterms(term),
        entry = set_entry(set, scope),
        sort_key = Enum.find(entry.columns, &(&1.source == {:sort_key, attribute})) do
      %{op: :add_column, table: entry.table, column: sort_key.name}
    end
    |> Enum.uniq()
  end

  # Each word over the rows pointing at this one, with the alias its join goes under.
  defp aggregates(terms, prefix \\ "$a") do
    terms
    |> Enum.flat_map(&subterms/1)
    |> Enum.filter(&referencing?/1)
    |> Enum.uniq()
    |> Enum.with_index()
    |> Enum.map(fn {aggregate, index} ->
      {aggregate, Mapper.quote_identifier("#{prefix}#{index}")}
    end)
  end

  defp cast_to_target(sql, {:enum, owner, name, _values}, entity_type, mapping, %{
         kind: :attribute,
         name: target_name,
         type: :enum
       })
       when {owner, name} != {entity_type, target_name} do
    "(#{sql})::text::#{enum_sql_type(mapping, entity_type, target_name)}"
  end

  defp cast_to_target(sql, _type, _entity_type, _mapping, _target), do: sql

  defp column_sql(scope, column) do
    "#{row_alias(scope)}.#{Mapper.quote_identifier(column.name)}"
  end

  # The time of what the given column holds, in the row under the given quoted alias.
  defp column_times(_row, %{source: :system, name: name}) when name in @fixed_columns, do: []

  defp column_times(_row, %{source: :system}), do: [:migration]

  defp column_times(row, column), do: [revision_sql(row, column.name)]

  defp copied_enum_values({:enum, owner, name, values}, entity_type, mapping, %{
         kind: :attribute,
         name: target_name,
         type: :enum
       })
       when {owner, name} != {entity_type, target_name} do
    target_sql_type = member_column!(mapping, entity_type, {:attribute, target_name}).sql_type

    Enum.map(values, &{target_sql_type, Codec.encode(&1, :enum)})
  end

  defp copied_enum_values(_type, _entity_type, _mapping, _target), do: []

  defp enum_sql_type(mapping, owner, name) do
    column = member_column!(mapping, owner, {:attribute, name})

    "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(column.sql_type)}"
  end

  defp hop(name, scope) do
    entry = Map.fetch!(scope.mapping, scope.entity)
    reference = Enum.find(entry.columns, &(&1.source == {:relationship, name}))
    target_entity = related_entity!(scope.mapping, reference.references)

    {reference, %{scope | depth: scope.depth + 1, entity: target_entity}}
  end

  defp hop_subquery(inner_sql, reference, inner_scope, scope) do
    target_table = scope.mapping[inner_scope.entity].table

    "(SELECT #{inner_sql} FROM #{qualified_table(target_table)} AS #{row_alias(inner_scope)} " <>
      "WHERE #{row_alias(inner_scope)}.\"id\" = #{column_sql(scope, reference)})"
  end

  # The tables of the rows the given to-one hops lead to, one after another.
  defp hop_tables([], _scope), do: []

  defp hop_tables([name | rest], scope) do
    {reference, inner_scope} = hop(name, scope)

    [reference.references | hop_tables(rest, inner_scope)]
  end

  # What the insert selects for the given column, or nil for one it leaves NULL.
  defp inserted_sql(%{name: "id"}, _value_sqls, _written_at, _revisions), do: ~s|"$new"."id"|

  defp inserted_sql(%{source: :revisions}, _value_sqls, _written_at, revisions), do: revisions

  defp inserted_sql(%{source: :system} = column, _value_sqls, written_at, _revisions) do
    if Mapper.sequence?(column), do: ~s|"$new"."n"|, else: written_at
  end

  defp inserted_sql(column, value_sqls, _written_at, _revisions), do: value_sqls[column.name]

  # One equal to the stamp is left out, as an unlisted field has it anyway. Each is an object of its own,
  # as PostgreSQL takes no more than 50 pairs in one call.
  defp inserted_revisions_sql([], _stamp), do: "'{}'::jsonb"

  defp inserted_revisions_sql(copied, stamp) do
    objects =
      Enum.map_join(copied, " || ", fn {name, times} ->
        newest =
          times
          |> Enum.map(&if(&1 == :migration, do: "#{stamp}::int8", else: &1))
          |> newest_sql()

        revision = ~s|COALESCE(#{newest}, #{Revisions.created_sql(~s("$r0".))})|

        revision_object(name, "NULLIF(#{revision}, #{stamp}::int8)")
      end)

    "jsonb_strip_nulls(#{objects})"
  end

  defp join_on(query, name) do
    ~s|LEFT JOIN (#{query}) AS #{name} ON #{name}.k = "$r0"."id"|
  end

  defp join_sql({{:count, {:referencing, type, ref}}, name}, scope) do
    {entry, key} = referencing_source(type, ref, scope)
    source = "FROM #{qualified_table(entry.table)} WHERE #{key} IS NOT NULL"

    join_on(WordSQL.count_by(key, source), name)
  end

  defp join_sql(
         {{:most_common, {:referencing, type, ref}, attribute, _kind, _ranks}, name},
         scope
       ) do
    {entry, key} = referencing_source(type, ref, scope)
    value = Mapper.quote_identifier(QueryCompiler.name_column(entry, attribute).name)

    sort_key =
      case Enum.find(entry.columns, &(&1.source == {:sort_key, attribute})) do
        nil -> nil
        column -> Mapper.quote_identifier(column.name)
      end

    source =
      "FROM #{qualified_table(entry.table)} WHERE #{key} IS NOT NULL AND #{value} IS NOT NULL"

    join_on(WordSQL.most_common_by(key, value, sort_key, source), name)
  end

  defp member_column!(mapping, owner, source) do
    mapping
    |> Map.fetch!(owner)
    |> Map.fetch!(:columns)
    |> Enum.find(&(&1.source == source))
  end

  # GREATEST skips NULLs, and is NULL when all it's given are.
  defp newest_sql([time]), do: time

  defp newest_sql(times), do: "GREATEST(#{Enum.join(times, ", ")})"

  # The id of the row a set hangs off, and the entity type it's of, read through the given to-one
  # hops. The last hop's reference is that id, so it needs no read of the row it points at.
  defp owner_id([], scope), do: {"#{row_alias(scope)}.\"id\"", scope.entity}

  defp owner_id([hop], scope) do
    {reference, inner_scope} = hop(hop, scope)

    {column_sql(scope, reference), inner_scope.entity}
  end

  defp owner_id([hop | rest], scope) do
    {reference, inner_scope} = hop(hop, scope)
    {inner_sql, owner} = owner_id(rest, inner_scope)

    {hop_subquery(inner_sql, reference, inner_scope, scope), owner}
  end

  # The times of a value read through the given to-one hops, each read as the value is. A reference
  # that changed leads to another value, so it counts too. With own_only it's all that counts.
  defp path_times([name], scope) do
    entry = Map.fetch!(scope.mapping, scope.entity)

    column_times(row_alias(scope), QueryCompiler.name_column(entry, name))
  end

  defp path_times([hop | _rest], %{own_only: true} = scope) do
    {reference, _inner_scope} = hop(hop, scope)

    [revision_sql(row_alias(scope), reference.name)]
  end

  defp path_times([hop | rest], scope) do
    {reference, inner_scope} = hop(hop, scope)

    inner_times =
      rest
      |> path_times(inner_scope)
      |> Enum.map(fn
        :migration -> :migration
        time -> hop_subquery(time, reference, inner_scope, scope)
      end)

    [revision_sql(row_alias(scope), reference.name) | inner_times]
  end

  defp qualified_table(table) do
    "#{Mapper.quote_identifier(Mapper.data_schema())}.#{Mapper.quote_identifier(table)}"
  end

  defp referencing?({:count, {:referencing, _type, _ref}}), do: true

  defp referencing?({:most_common, {:referencing, _type, _ref}, _attribute, _kind, _ranks}) do
    true
  end

  defp referencing?(_term), do: false

  defp referencing_source(type, ref, scope) do
    entry = Map.fetch!(scope.mapping, type)
    column = Enum.find(entry.columns, &(&1.source == {:relationship, ref}))

    {entry, Mapper.quote_identifier(column.name)}
  end

  defp related_entity!(mapping, table) do
    {entity_type, _entry} = Enum.find(mapping, fn {_type, entry} -> entry.table == table end)

    entity_type
  end

  defp render_terms(terms, entity_type, mapping) do
    aggregates = aggregates(terms)
    scope = %{aggregates: Map.new(aggregates), depth: 0, entity: entity_type, mapping: mapping}

    {sqls, reversed_params} = terms_sql(terms, scope, [])
    joins = Enum.map_join(aggregates, " ", &join_sql(&1, scope))

    {sqls, joins, Enum.reverse(reversed_params)}
  end

  defp revision_key(column), do: "'#{String.replace(column, "'", "''")}'"

  defp revision_object(column, sql), do: "jsonb_build_object(#{revision_key(column)}, #{sql})"

  defp revision_sql(row, column) do
    column
    |> revision_key()
    |> Revisions.stored_sql("#{row}.")
  end

  defp row_alias(%{depth: depth}), do: Mapper.quote_identifier("$r#{depth}")

  defp set_entry({:referencing, type, _ref}, scope), do: Map.fetch!(scope.mapping, type)

  defp set_entry({:relationship, path}, scope) do
    {_owner_id_sql, join_table} = set_source(path, scope)

    Map.fetch!(scope.mapping, related_entity!(scope.mapping, join_table.target_table))
  end

  defp set_source(path, scope) do
    {hops, [set_name]} = Enum.split(path, -1)
    {owner_id_sql, owner} = owner_id(hops, scope)

    join_table =
      scope.mapping
      |> Map.fetch!(owner)
      |> Map.fetch!(:join_tables)
      |> Enum.find(&(&1.relationship == set_name))

    {owner_id_sql, join_table}
  end

  # The tables that tell which rows the given set holds. The last hop is the reference owner_id/2
  # reads, not the row it points at.
  defp set_tables({:referencing, type, _ref}, scope), do: [Map.fetch!(scope.mapping, type).table]

  defp set_tables({:relationship, path}, scope) do
    {_owner_id_sql, join_table} = set_source(path, scope)

    [join_table.name | hop_tables(Enum.drop(path, -2), scope)]
  end

  # How long a row has been in a set has no revision, but the row's own reference leading to it has one.
  defp set_times({:relationship, [hop, _next | _rest]}, %{own_only: true} = scope) do
    {reference, _inner_scope} = hop(hop, scope)

    [revision_sql(row_alias(scope), reference.name)]
  end

  defp set_times(_set, _scope), do: [:migration]

  defp slot(value, type, scope, reversed_params) do
    encoded = Codec.encode(value, Resolver.codec_type(type))
    number = length(reversed_params) + 1

    {"$#{number}::#{sql_type(type, scope.mapping)}", [encoded | reversed_params]}
  end

  # A string orders by its sort key and then itself, the pair the query compiler orders by. Any
  # other value orders by itself, an enum in its type's declared order.
  defp sort_key_sql(entry, attribute, scope) do
    case Enum.find(entry.columns, &(&1.source == {:sort_key, attribute})) do
      nil -> nil
      sort_key -> column_sql(scope, sort_key)
    end
  end

  defp sql_type({:enum, owner, name, _values}, mapping), do: enum_sql_type(mapping, owner, name)

  defp sql_type({:reference, _target}, _mapping), do: "uuid"

  defp sql_type(type, _mapping), do: Map.fetch!(@plain_sql_types, type)

  defp subterms({:at, {:split, text, separator}, position} = term) do
    [term | Enum.flat_map([text, separator, position], &subterms/1)]
  end

  defp subterms({kind, terms} = term) when kind in [:coalesce, :concat] do
    [term | Enum.flat_map(terms, &subterms/1)]
  end

  defp subterms(term), do: [term]

  defp term_sql({:value, value, type}, scope, reversed_params) do
    slot(value, type, scope, reversed_params)
  end

  defp term_sql({:name, [name], _type}, scope, reversed_params) do
    entry = Map.fetch!(scope.mapping, scope.entity)

    {column_sql(scope, QueryCompiler.name_column(entry, name)), reversed_params}
  end

  # One scalar subquery per hop, each with an alias of its own, so a self-relationship reads
  # another row rather than itself. A nil reference finds no row, which reads as NULL.
  defp term_sql({:name, [hop | rest], type}, scope, reversed_params) do
    {reference, inner_scope} = hop(hop, scope)

    {inner_sql, new_params} = term_sql({:name, rest, type}, inner_scope, reversed_params)

    {hop_subquery(inner_sql, reference, inner_scope, scope), new_params}
  end

  defp term_sql({:concat, operands}, scope, reversed_params) do
    {operand_sqls, new_params} = terms_sql(operands, scope, reversed_params)

    {WordSQL.concat(operand_sqls), new_params}
  end

  defp term_sql(
         {:at, {:split, text, {:value, separator, :string}}, {:value, position, :integer}},
         scope,
         reversed_params
       ) do
    {text_sql, params_after_text} = term_sql(text, scope, reversed_params)
    {separator_sql, new_params} = slot(separator, :string, scope, params_after_text)

    {WordSQL.at_split(text_sql, separator_sql, position), new_params}
  end

  defp term_sql({:coalesce, values}, scope, reversed_params) do
    {value_sqls, new_params} = terms_sql(values, scope, reversed_params)

    {WordSQL.coalesce(value_sqls), new_params}
  end

  defp term_sql({:count, {:referencing, _type, _ref}} = term, scope, reversed_params) do
    {"COALESCE(#{Map.fetch!(scope.aggregates, term)}.v, 0)", reversed_params}
  end

  defp term_sql({:count, {:relationship, path}}, scope, reversed_params) do
    {owner_id_sql, join_table} = set_source(path, scope)
    join_alias = Mapper.quote_identifier("$j#{scope.depth + 1}")

    source =
      "FROM #{qualified_table(join_table.name)} AS #{join_alias} " <>
        "WHERE #{join_alias}.\"source_id\" = #{owner_id_sql}"

    {WordSQL.count(source), reversed_params}
  end

  defp term_sql(
         {:most_common, {:referencing, _type, _ref}, _attribute, _kind, _ranks} = term,
         scope,
         reversed_params
       ) do
    {"#{Map.fetch!(scope.aggregates, term)}.v", reversed_params}
  end

  defp term_sql(
         {:most_common, {:relationship, path}, attribute, _type, _ranks},
         scope,
         reversed_params
       ) do
    {owner_id_sql, join_table} = set_source(path, scope)
    target_entity = related_entity!(scope.mapping, join_table.target_table)
    target_entry = Map.fetch!(scope.mapping, target_entity)
    join_alias = Mapper.quote_identifier("$j#{scope.depth + 1}")
    row_scope = %{scope | depth: scope.depth + 1, entity: target_entity}
    value_sql = column_sql(row_scope, QueryCompiler.name_column(target_entry, attribute))

    row = row_alias(row_scope)

    source =
      ~s|FROM #{qualified_table(target_entry.table)} AS #{row} | <>
        ~s|JOIN #{qualified_table(join_table.name)} AS #{join_alias} | <>
        ~s|ON #{join_alias}."target_id" = #{row}."id" | <>
        ~s|WHERE #{join_alias}."source_id" = #{owner_id_sql}|

    sql =
      WordSQL.most_common(value_sql, sort_key_sql(target_entry, attribute, row_scope), source)

    {sql, reversed_params}
  end

  defp term_times({:name, path, _type}, scope), do: path_times(path, scope)

  # An Elixir fn reads only the row.
  defp term_times({:function, _module, _function, args, _type}, scope) do
    Enum.flat_map(args, &path_times([&1], scope))
  end

  defp term_times(
         {:most_common, {:referencing, type, _ref}, attribute, _type, _ranks} = term,
         %{aggregates: aggregates} = scope
       )
       when is_map_key(aggregates, term) do
    column =
      scope.mapping
      |> Map.fetch!(type)
      |> QueryCompiler.name_column(attribute)

    joined = "#{Map.fetch!(aggregates, term)}.t"

    if :migration in column_times(row_alias(scope), column),
      do: [:migration, joined],
      else: [joined]
  end

  defp term_times({:count, set}, scope), do: set_times(set, scope)

  defp term_times({:most_common, set, _attribute, _type, _ranks}, scope) do
    set_times(set, scope)
  end

  defp term_times(_term, _scope), do: []

  # The tables the given word itself reads, as term_sql/3 and join_sql/2 render it.
  defp term_tables({:name, path, _type}, scope) do
    path
    |> Enum.drop(-1)
    |> hop_tables(scope)
  end

  defp term_tables({:count, set}, scope), do: set_tables(set, scope)

  defp term_tables({:most_common, set, _attribute, _type, _ranks}, scope) do
    [set_entry(set, scope).table | set_tables(set, scope)]
  end

  defp term_tables(_term, _scope), do: []

  defp terms_sql(terms, scope, reversed_params) do
    Enum.map_reduce(terms, reversed_params, &term_sql(&1, scope, &2))
  end

  # The rows pointing at this one are aggregated once and joined, as for the values. With own_only they
  # count only where most_common over them is the whole value, see render_times/3.
  defp terms_times(terms, entity_type, mapping, own_only: own_only) do
    aggregates =
      terms
      |> aggregates("$t")
      |> Enum.filter(fn {term, _name} ->
        elem(term, 0) == :most_common and (not own_only or term in terms)
      end)

    scope = %{
      aggregates: Map.new(aggregates),
      depth: 0,
      entity: entity_type,
      mapping: mapping,
      own_only: own_only
    }

    times =
      Enum.map(terms, fn term ->
        term
        |> subterms()
        |> Enum.flat_map(&term_times(&1, scope))
        |> Enum.uniq()
      end)

    {times, Enum.map_join(aggregates, " ", &times_join_sql(&1, scope))}
  end

  # A row holding nil counts too, since taking a value away is a change like any other.
  defp times_join_sql(
         {{:most_common, {:referencing, type, ref}, attribute, _type, _ranks}, name},
         scope
       ) do
    {entry, key} = referencing_source(type, ref, scope)
    table = qualified_table(entry.table)
    reference = Enum.find(entry.columns, &(&1.source == {:relationship, ref}))

    times =
      for column <- [reference, QueryCompiler.name_column(entry, attribute)],
          time <- column_times(table, column),
          time != :migration,
          do: time

    join_on(
      "SELECT #{key} AS k, MAX(#{newest_sql(times)}) AS t FROM #{table} " <>
        "WHERE #{key} IS NOT NULL GROUP BY #{key}",
      name
    )
  end
end
