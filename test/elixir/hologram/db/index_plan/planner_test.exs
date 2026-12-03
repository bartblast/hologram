defmodule Hologram.DB.IndexPlan.PlannerTest do
  # async: false - the indexes each test builds lock their table until the sandbox rolls back.
  use Hologram.Test.FixtureDatabaseCase, async: false
  use Hologram.DB

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.DDL
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Introspection
  alias Hologram.DB.QueryCompiler
  alias Hologram.Query.Stage
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module52

  # What Postgres plans the given query's statement with: the plan's indexes built, inside the
  # sandbox's transaction, and sequential scans priced out, so that an index serving the statement
  # is the one the plan reads. The tables are empty, so the planner would scan them otherwise.
  # Unnamed, so the statement is planned with its values, as the runner's are.
  defp explain(query, policy \\ nil, settings \\ []) do
    term = Stage.normalize(query)

    explain_planned(term, term, policy, settings)
  end

  # As explain/3, but with the plan's indexes the ones the given planned term needs - a term with a
  # placeholder the run term binds.
  defp explain_planned(planned_term, term, policy, settings) do
    mapping = DB.mapping()

    plan =
      planned_term
      |> IndexPlan.needs(mapping, policy)
      |> IndexPlan.select(mapping)

    build_indexes(plan)

    Enum.each(["enable_seqscan = off" | settings], fn setting ->
      {:ok, _result} = Connection.query("SET LOCAL #{setting}")
    end)

    compiled = QueryCompiler.compile(term, mapping, policy)
    values = Enum.map(compiled.params, fn {:value, value} -> value end)

    {:ok, %{rows: [[[%{"Plan" => root}]]]}} =
      Connection.query("EXPLAIN (FORMAT JSON) " <> compiled.sql, values)

    {plan_index_names(plan), nodes(root)}
  end

  # Builds the plan's indexes the schema doesn't hold already, as a framework need's.
  defp build_indexes(plan) do
    schema = Introspection.schema()

    for {table, indexes} <- plan,
        {name, definition} <- indexes,
        not Map.has_key?(schema.tables[table].indexes, name) do
      op = Map.merge(definition, %{op: :create_index, table: table, index: name})

      op
      |> DDL.statements()
      |> Enum.each(&({:ok, _result} = Connection.query(&1)))
    end
  end

  defp plan_index_names(plan) do
    plan
    |> Enum.flat_map(fn {_table, indexes} -> Map.keys(indexes) end)
    |> Enum.sort()
  end

  # Gives Module2's table rows none of the tests' predicates match, inside the sandbox's
  # transaction, and the statistics that count them - the row count ANALYZE leaves in pg_class
  # outlives the rollback, the column statistics don't. A table an autovacuum or an ANALYZE has seen
  # empty is known to hold no rows, and over no rows a scan of the primary key, which gives the
  # order by id, costs less than any plan that has to sort.
  defp fill_module2 do
    {:ok, _result} =
      Connection.query("""
      INSERT INTO "hologram_data"."test_fixtures_entity_module2"
        ("id", "a", "c", "c_$sort", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      SELECT gen_random_uuid(), false, 'a' || i, 'a' || i, now(), now(), 0, now(), 0, now(), '{}'
      FROM generate_series(1, 1000) AS i
      """)

    {:ok, _result} = Connection.query(~s{ANALYZE "hologram_data"."test_fixtures_entity_module2"})

    :ok
  end

  # Gives Module26's and Module28's tables rows, one message per channel, none of which the tests'
  # predicates match, and the statistics that count them - see fill_module2/0 for why.
  defp fill_module26_and_module28 do
    {:ok, _result} =
      Connection.query("""
      INSERT INTO "hologram_data"."test_fixtures_entity_module26"
        ("id", "name", "name_$sort", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      SELECT gen_random_uuid(), 'a' || i, 'a' || i, now(), now(), 0, now(), 0, now(), '{}'
      FROM generate_series(1, 1000) AS i
      """)

    {:ok, _result} =
      Connection.query("""
      INSERT INTO "hologram_data"."test_fixtures_entity_module28"
        ("id", "body", "body_$sort", "channel_id", "position", "created_at", "server_created_at", "server_created_seq", "server_updated_at", "server_updated_seq", "updated_at", "$revisions")
      SELECT gen_random_uuid(), "name", "name_$sort", "id", 0, now(), now(), 0, now(), 0, now(), '{}'
      FROM "hologram_data"."test_fixtures_entity_module26"
      """)

    {:ok, _result} = Connection.query(~s{ANALYZE "hologram_data"."test_fixtures_entity_module26"})
    {:ok, _result} = Connection.query(~s{ANALYZE "hologram_data"."test_fixtures_entity_module28"})

    :ok
  end

  defp nodes(node), do: [node | Enum.flat_map(node["Plans"] || [], &nodes/1)]

  # The conditions the scans of the given index narrow it by - not the filters applied to the rows
  # they read.
  defp index_conds(nodes, index_name) do
    for %{"Index Name" => ^index_name, "Index Cond" => index_cond} <- nodes, do: index_cond
  end

  defp node_types(nodes), do: Enum.map(nodes, & &1["Node Type"])

  defp read_index_names(nodes) do
    nodes
    |> Enum.map(& &1["Index Name"])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp rule(entity_type, predicates) do
    %{predicates: Stage.predicate_triples!(entity_type, predicates), to: nil, via: nil}
  end

  test "reads the indexes of two read rules in one BitmapOr" do
    fill_module2()
    policy = %{anonymous?: false, rules: [rule(Module2, a: true), rule(Module2, c: "x")]}

    {index_names, nodes} = explain(Module2, policy)

    assert length(index_names) == 2
    assert read_index_names(nodes) == index_names
    assert "BitmapOr" in node_types(nodes)
  end

  test "reads a string equality through the sort key's index" do
    fill_module2()
    {[index_name], nodes} = explain(filter(Module2, c == "x"))

    assert read_index_names(nodes) == [index_name]
    assert [index_cond] = index_conds(nodes, index_name)
    assert index_cond =~ ~s{("c_$sort" = }
  end

  test "reads a string range through the sort key's index" do
    fill_module2()
    {[index_name], nodes} = explain(filter(Module2, c >= "m"))

    assert read_index_names(nodes) == [index_name]
    assert [index_cond] = index_conds(nodes, index_name)
    assert index_cond =~ ~s{("c_$sort" >= }
  end

  # Sorting priced out too: a plan that sorts anyway is one no index gives the order of.
  test "reads a bounded sort in the index's order, sorting nothing" do
    query =
      Module52
      |> filter(slug == "x")
      |> take(5)

    {[index_name], nodes} = explain(query, nil, ["enable_sort = off"])

    assert read_index_names(nodes) == [index_name]
    refute "Sort" in node_types(nodes)
  end

  test "reads a bounded descending sort on a column that can be nil in the index's order" do
    query =
      Module2
      |> sort(b: :desc)
      |> take(5)

    {[index_name], nodes} = explain(query, nil, ["enable_sort = off"])

    assert read_index_names(nodes) == [index_name]
    refute "Sort" in node_types(nodes)
  end

  test "reads a bounded sort with a placeholder direction on a column that can be nil in the index's order, either way" do
    planned = %{Stage.normalize(Module2) | sort: [{:b, {:placeholder, :dir}}], take: 5}

    for direction <- [:asc, :desc] do
      query =
        Module2
        |> sort(b: ^direction)
        |> take(5)
        |> Stage.normalize()

      {index_names, nodes} = explain_planned(planned, query, nil, ["enable_sort = off"])

      assert length(index_names) == 2
      assert [index_name] = read_index_names(nodes)
      assert index_name in index_names
      refute "Sort" in node_types(nodes)
    end
  end

  test "reads the related rows of an inverse level through the plan's index" do
    fill_module26_and_module28()

    query = filter(Module26, none(m <- messages, m.body == "y" and m.position > 1))

    {[index_name], nodes} = explain(query)

    assert index_name in read_index_names(nodes)
  end
end
