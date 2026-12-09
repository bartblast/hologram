defmodule Hologram.Migration.Value.SQLTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.Value.SQL

  alias Hologram.DB.Codec
  alias Hologram.DB.Mapper
  alias Hologram.DB.Revisions
  alias Hologram.Entity.Model

  @uuid "018f0000-0000-7000-8000-000000000000"

  @model %{
    Model.empty()
    | entity_types: %{
        MyApp.Address => %{
          attributes: [
            {:city, :string, [optional: true]},
            {:rank, :integer, [optional: true]},
            {:state, :enum, [values: [:draft, :live]]},
            {:street, :string, []}
          ],
          relationships: [
            {:owner, MyApp.User, [optional: true]},
            {:tags, [MyApp.Tag], []},
            {:trip, MyApp.Trip, [optional: true]}
          ],
          roles: [],
          uniques: []
        },
        MyApp.Trip => %{
          attributes: [
            {:kind, :enum, [values: [:draft, :live, :old]]},
            {:state, :enum, [values: [:draft, :live]]},
            {:title, :string, []}
          ],
          relationships: [
            {:owner, MyApp.User, []},
            {:parent, MyApp.Trip, [optional: true]},
            {:tags, [MyApp.Tag], []}
          ],
          roles: [],
          uniques: []
        },
        MyApp.Tag => %{
          attributes: [{:label, :string, []}, {:rank, :integer, []}],
          relationships: [],
          roles: [],
          uniques: []
        },
        MyApp.User => %{
          attributes: [{:name, :string, []}],
          relationships: [],
          roles: [],
          uniques: []
        }
      },
      roles: [],
      user_entity_type: nil
  }

  @state {:enum, MyApp.Trip, :state, [:draft, :live]}

  defp address_entry, do: Map.fetch!(mapping(), MyApp.Address)

  defp mapping, do: Mapper.derive_from_model!(@model)

  defp rendered(
         term,
         type,
         target \\ %{kind: :attribute, line: 1, name: :title, opts: [], type: :string}
       ) do
    {sql, "", params} = render(%{term: term, type: type}, MyApp.Trip, mapping(), target)

    {sql, params}
  end

  defp stored(row, column), do: Revisions.stored_sql("'#{column}'", "#{row}.")

  describe "render/4" do
    test "reads a column of the row" do
      assert rendered({:name, [:title], :string}, :string) == {~s("$r0"."title"), []}
    end

    test "reads a reference" do
      assert rendered({:name, [:owner_id], :uuid}, :uuid) == {~s("$r0"."owner_id"), []}
    end

    test "reads a system column" do
      assert rendered({:name, [:created_at], :datetime}, :datetime) ==
               {~s("$r0"."created_at"), []}
    end

    test "reads through a to-one in a subquery" do
      assert rendered({:name, [:owner, :name], :string}, :string) ==
               {~s|(SELECT "$r1"."name" FROM "hologram_data"."my_app_user" AS "$r1" | <>
                  ~s|WHERE "$r1"."id" = "$r0"."owner_id")|, []}
    end

    test "gives each hop an alias of its own on a self-relationship" do
      {sql, []} = rendered({:name, [:parent, :parent, :title], :string}, :string)

      assert sql =~ ~s("$r1"."id" = "$r0"."parent_id")
      assert sql =~ ~s("$r2"."id" = "$r1"."parent_id")
      assert sql =~ ~s(SELECT "$r2"."title")
    end

    test "binds a string value cast to text" do
      term = {:concat, [{:value, "to ", :string}, {:name, [:title], :string}]}

      assert rendered(term, :string) == {~s|($1::text \|\| "$r0"."title")|, ["to "]}
    end

    test "numbers the parameters in order" do
      term =
        {:coalesce,
         [{:value, "a", :string}, {:concat, [{:value, "b", :string}, {:value, "c", :string}]}]}

      assert rendered(term, :string) ==
               {"COALESCE($1::text, ($2::text || $3::text))", ["a", "b", "c"]}
    end

    test "casts each type of value" do
      for {value, type, sql_type} <- [
            {true, :boolean, "boolean"},
            {~D[2026-01-01], :date, "date"},
            {1.5, :float, "float8"},
            {1, :integer, "int8"},
            {~T[10:00:00.000000], :time, "time"}
          ] do
        assert rendered({:value, value, type}, type) == {"$1::#{sql_type}", [value]}
      end
    end

    test "encodes a datetime" do
      value = ~U[2026-01-01 00:00:00.000000Z]

      assert rendered({:value, value, :datetime}, :datetime) == {"$1::timestamptz", [value]}
    end

    test "encodes a uuid" do
      assert rendered({:value, @uuid, :uuid}, :uuid) ==
               {"$1::uuid", [Codec.encode(@uuid, :uuid)]}
    end

    test "encodes a reference as its id" do
      id = "02wLIRxqmq3AUo6vl2OW36"
      type = {:reference, MyApp.User}

      assert rendered({:value, id, type}, type) == {"$1::uuid", [Codec.encode(id, :id)]}
    end

    test "casts an enum value to its schema-qualified type" do
      target = %{
        kind: :attribute,
        line: 1,
        name: :state,
        opts: [values: [:draft, :live]],
        type: :enum
      }

      assert {sql, ["live"]} = rendered({:value, :live, @state}, @state, target)
      assert sql == ~s($1::"hologram_data"."my_app_trip_state_$enum")
    end

    test "renders a part of a split" do
      term =
        {:at, {:split, {:name, [:title], :string}, {:value, ", ", :string}},
         {:value, 1, :integer}}

      assert rendered(term, :string) ==
               {~s|(string_to_array($1::text \|\| ("$r0"."title"), $1::text))[3]|, [", "]}
    end

    test "counts a stored to-many through its join table" do
      assert rendered({:count, {:relationship, [:tags]}}, :integer) ==
               {~s|(SELECT COUNT(*) FROM "hologram_data"."my_app_trip_tags_$join" AS "$j1" | <>
                  ~s|WHERE "$j1"."source_id" = "$r0"."id")|, []}
    end

    test "counts a to-many through a to-one by its reference" do
      {sql, []} = rendered({:count, {:relationship, [:parent, :tags]}}, :integer)

      assert sql =~ ~s("$j1"."source_id" = "$r0"."parent_id")
    end

    test "reads a to-many two hops away through a subquery" do
      {sql, []} = rendered({:count, {:relationship, [:parent, :parent, :tags]}}, :integer)

      assert sql =~ ~s|"$j1"."source_id" = (SELECT "$r1"."parent_id" |
    end

    test "orders the most common string by its sort key and then itself" do
      term = {:most_common, {:relationship, [:tags]}, :label, :string, nil}

      assert rendered(term, :string) ==
               {~s|(SELECT "$r1"."label" FROM "hologram_data"."my_app_tag" AS "$r1" | <>
                  ~s|JOIN "hologram_data"."my_app_trip_tags_$join" AS "$j1" | <>
                  ~s|ON "$j1"."target_id" = "$r1"."id" WHERE "$j1"."source_id" = "$r0"."id" | <>
                  ~s|AND "$r1"."label" IS NOT NULL | <>
                  ~s|GROUP BY "$r1"."label" | <>
                  ~s|ORDER BY COUNT(*) DESC, MIN("$r1"."label_$sort"), "$r1"."label" LIMIT 1)|,
                []}
    end

    test "orders any other most common value by itself" do
      term = {:most_common, {:relationship, [:tags]}, :rank, :integer, nil}

      {sql, []} = rendered(term, :integer)

      assert sql =~ ~s|GROUP BY "$r1"."rank" ORDER BY COUNT(*) DESC, "$r1"."rank" LIMIT 1|
    end

    test "casts an enum of another attribute to the target's type" do
      target = %{
        kind: :attribute,
        line: 1,
        name: :kind,
        opts: [values: [:draft, :live, :old]],
        type: :enum
      }

      assert {sql, []} = rendered({:name, [:state], @state}, @state, target)
      assert sql == ~s|("$r0"."state")::text::"hologram_data"."my_app_trip_kind_$enum"|
    end

    test "leaves an enum of the target's own attribute uncast" do
      target = %{
        kind: :attribute,
        line: 1,
        name: :state,
        opts: [values: [:draft, :live]],
        type: :enum
      }

      assert rendered({:name, [:state], @state}, @state, target) == {~s("$r0"."state"), []}
    end
  end

  describe "render/4, the rows pointing at this one" do
    @target %{kind: :attribute, line: 1, name: :title, opts: [], type: :string}

    @count_target %{kind: :attribute, line: 1, name: :rank, opts: [], type: :integer}

    @count {:count, {:referencing, MyApp.Trip, :parent}}

    @most_common {:most_common, {:referencing, MyApp.Trip, :parent}, :title, :string, nil}

    test "joins one aggregate for a count, with no subquery per row" do
      assert render(%{term: @count, type: :integer}, MyApp.Trip, mapping(), @count_target) ==
               {~s|COALESCE("$a0".v, 0)|,
                ~s|LEFT JOIN (SELECT "parent_id" AS k, COUNT(*) AS v | <>
                  ~s|FROM "hologram_data"."my_app_trip" WHERE "parent_id" IS NOT NULL | <>
                  ~s|GROUP BY "parent_id") AS "$a0" ON "$a0".k = "$r0"."id"|, []}
    end

    test "joins one aggregate for a most_common, ordered as the word orders" do
      {fragment, joins, []} =
        render(%{term: @most_common, type: :string}, MyApp.Trip, mapping(), @target)

      assert fragment == ~s("$a0".v)

      assert joins ==
               ~s|LEFT JOIN (SELECT DISTINCT ON (k) k, v FROM (SELECT "parent_id" AS k, | <>
                 ~s|"title" AS v, COUNT(*) AS n, MIN("title_$sort") AS s | <>
                 ~s|FROM "hologram_data"."my_app_trip" WHERE "parent_id" IS NOT NULL | <>
                 ~s|AND "title" IS NOT NULL GROUP BY "parent_id", "title") AS grouped | <>
                 ~s|ORDER BY k, n DESC, s, v) AS "$a0" ON "$a0".k = "$r0"."id"|
    end

    test "joins a word used twice once" do
      term = {:coalesce, [@most_common, @most_common]}

      {fragment, joins, []} = render(%{term: term, type: :string}, MyApp.Trip, mapping(), @target)

      assert fragment == ~s|COALESCE("$a0".v, "$a0".v)|
      assert length(String.split(joins, "LEFT JOIN")) == 2
    end

    test "names the sort key the word orders by" do
      assert sort_keys(%{term: @most_common}, MyApp.Trip, mapping()) == [
               %{op: :add_column, table: "my_app_trip", column: "title_$sort"}
             ]
    end
  end

  describe "fill_statement/4" do
    @table "my_app_trip"

    test "writes every row of a statement with no joins" do
      assert fill_statement(@table, "title", {"$1::text", "", ["a"]}) ==
               ~s|UPDATE "hologram_data"."my_app_trip" AS "$r0" SET "title" = $1::text|
    end

    test "writes only the rows holding NULL, returning their ids" do
      assert fill_statement(@table, "title", {"$1::text", "", ["a"]},
               nulls_only: true,
               returning: true
             ) ==
               ~s|UPDATE "hologram_data"."my_app_trip" AS "$r0" SET "title" = $1::text | <>
                 ~s|WHERE "$r0"."title" IS NULL RETURNING "$r0"."id"|
    end

    test "reads the row through a self-join when it has joins" do
      assert fill_statement(@table, "rank", {~s|"$a0".v|, "LEFT JOIN x", []}) ==
               ~s|UPDATE "hologram_data"."my_app_trip" AS "$u" SET "rank" = "$a0".v | <>
                 ~s|FROM "hologram_data"."my_app_trip" AS "$r0" LEFT JOIN x | <>
                 ~s|WHERE "$u"."id" = "$r0"."id"|
    end

    test "writes only the rows holding NULL through a self-join, returning their ids" do
      assert fill_statement(@table, "rank", {~s|"$a0".v|, "LEFT JOIN x", []},
               nulls_only: true,
               returning: true
             ) ==
               ~s|UPDATE "hologram_data"."my_app_trip" AS "$u" SET "rank" = "$a0".v | <>
                 ~s|FROM "hologram_data"."my_app_trip" AS "$r0" LEFT JOIN x | <>
                 ~s|WHERE "$u"."id" = "$r0"."id" AND "$u"."rank" IS NULL RETURNING "$u"."id"|
    end

    test "stores the column's revision when given times" do
      assert fill_statement(@table, "title", {"$1::text", "", ["a"]}, times: {["a"], ""}) ==
               ~s|UPDATE "hologram_data"."my_app_trip" AS "$r0" SET "title" = $1::text| <>
                 set_revision_sql(~s("$r0"), "title", ["a"])
    end

    test "reads the times through their joins, after the value's" do
      assert fill_statement(@table, "rank", {~s|"$a0".v|, "LEFT JOIN x", []},
               times: {[~s|"$t0".t|], "LEFT JOIN y"}
             ) ==
               ~s|UPDATE "hologram_data"."my_app_trip" AS "$u" SET "rank" = "$a0".v| <>
                 set_revision_sql(~s("$u"), "rank", [~s|"$t0".t|]) <>
                 ~s| FROM "hologram_data"."my_app_trip" AS "$r0" LEFT JOIN x LEFT JOIN y | <>
                 ~s|WHERE "$u"."id" = "$r0"."id"|
    end
  end

  describe "enum_uses/4" do
    setup do
      [
        target: %{
          kind: :attribute,
          line: 1,
          name: :kind,
          opts: [values: [:draft, :live, :old]],
          type: :enum
        }
      ]
    end

    test "lists a literal under its own type, nested or not", %{target: target} do
      term = {:coalesce, [{:name, [:state], @state}, {:value, :live, @state}]}

      assert enum_uses(%{term: term, type: @state}, MyApp.Trip, mapping(), %{
               target
               | name: :state,
                 opts: [values: [:draft, :live]]
             }) == [{"my_app_trip_state_$enum", "live"}]
    end

    test "lists every value a copy casts into the target's type", %{target: target} do
      assert enum_uses(
               %{term: {:name, [:state], @state}, type: @state},
               MyApp.Trip,
               mapping(),
               target
             ) ==
               [{"my_app_trip_kind_$enum", "draft"}, {"my_app_trip_kind_$enum", "live"}]
    end

    test "lists nothing for a read of the target's own type", %{target: target} do
      own = {:enum, MyApp.Trip, :kind, [:draft, :live, :old]}

      assert enum_uses(%{term: {:name, [:kind], own}, type: own}, MyApp.Trip, mapping(), target) ==
               []
    end
  end

  describe "filled_repeat_statement/6" do
    @table "my_app_trip"

    test "skips the keys holding NULL in any column when every column is not-null" do
      statement =
        filled_repeat_statement(
          @table,
          ["owner_id", "rank"],
          "rank",
          ["owner_id", "rank"],
          "$1",
          ""
        )

      assert statement ==
               ~s|SELECT COUNT(*) FROM (SELECT 1 FROM (SELECT "$r0"."owner_id" AS "$k0", | <>
                 ~s|COALESCE("$r0"."rank", $1) AS "$k1", "$r0"."rank" IS NULL AS "$filled" | <>
                 ~s|FROM "hologram_data"."my_app_trip" AS "$r0" ) AS "$keys" | <>
                 ~s|WHERE "$k0" IS NOT NULL AND "$k1" IS NOT NULL GROUP BY "$k0", "$k1" | <>
                 ~s|HAVING COUNT(*) > 1 AND COUNT(*) FILTER (WHERE "$filled") > 0) AS duplicates|
    end

    test "skips the keys holding NULL in a not-null column, the filled one read after the fill" do
      statement =
        filled_repeat_statement(
          @table,
          ["owner_id", "rank"],
          "rank",
          ["rank"],
          ~s|"$a0".v|,
          "LEFT JOIN x"
        )

      assert statement ==
               ~s|SELECT COUNT(*) FROM (SELECT 1 FROM (SELECT "$r0"."owner_id" AS "$k0", | <>
                 ~s|COALESCE("$r0"."rank", "$a0".v) AS "$k1", "$r0"."rank" IS NULL AS "$filled" | <>
                 ~s|FROM "hologram_data"."my_app_trip" AS "$r0" LEFT JOIN x) AS "$keys" | <>
                 ~s|WHERE "$k1" IS NOT NULL GROUP BY "$k0", "$k1" | <>
                 ~s|HAVING COUNT(*) > 1 AND COUNT(*) FILTER (WHERE "$filled") > 0) AS duplicates|
    end

    test "compares nulls as values with no not-null columns" do
      statement = filled_repeat_statement(@table, ["owner_id", "rank"], "rank", [], "$1", "")

      assert statement ==
               ~s|SELECT COUNT(*) FROM (SELECT 1 FROM (SELECT "$r0"."owner_id" AS "$k0", | <>
                 ~s|COALESCE("$r0"."rank", $1) AS "$k1", "$r0"."rank" IS NULL AS "$filled" | <>
                 ~s|FROM "hologram_data"."my_app_trip" AS "$r0" ) AS "$keys" GROUP BY "$k0", "$k1" | <>
                 ~s|HAVING COUNT(*) > 1 AND COUNT(*) FILTER (WHERE "$filled") > 0) AS duplicates|
    end
  end

  describe "filled_revision_sql/3" do
    test "gives the newest of the listed revision and the times, or NULL when it's the one there" do
      assert filled_revision_sql(~s("$u"), "title", ["a", "b"]) ==
               ~s/NULLIF(GREATEST(("$u"."$revisions"->>'title')::int8, a, b), / <>
                 stored(~s("$u"), "title") <> ")"
    end
  end

  describe "insert_statement/5" do
    @relation ~s(pg_temp."$created")

    setup do
      [written: %{times: {%{}, ""}, written_at: ~U[2026-01-01 00:00:00.000000Z]}]
    end

    test "writes each column of the row, leaving the ones not given and the companions out", %{
      written: written
    } do
      rendered = {[{"street", "$1::text"}, {"owner_id", ~s("$r0"."owner_id")}], "", ["a"]}

      {statement, _params} =
        insert_statement("my_app_trip", address_entry(), rendered, @relation, written)

      assert statement ==
               ~s|WITH "$new" AS MATERIALIZED (SELECT "source_id", "id", | <>
                 ~s|"hologram_system"."next_oplog_seq"() AS "n" | <>
                 ~s|FROM (SELECT "source_id", "id" FROM pg_temp."$created" | <>
                 ~s|ORDER BY "source_id" OFFSET 0) AS "$sorted") | <>
                 ~s|INSERT INTO "hologram_data"."my_app_address" ("id", "street", "owner_id", | <>
                 ~s|"created_at", "server_created_at", "server_created_seq", | <>
                 ~s|"server_updated_at", "server_updated_seq", "updated_at", "$revisions") | <>
                 ~s|SELECT "$new"."id", $1::text, "$r0"."owner_id", $2::timestamptz, | <>
                 ~s|$2::timestamptz, "$new"."n", $2::timestamptz, "$new"."n", | <>
                 ~s|$2::timestamptz, '{}'::jsonb | <>
                 ~s|FROM "hologram_data"."my_app_trip" AS "$r0" | <>
                 ~s|JOIN "$new" ON "$new"."source_id" = "$r0"."id"|
    end

    test "binds the moment after the values", %{written: written} do
      rendered = {[{"street", "$1::text"}], "", ["a"]}

      {_statement, params} =
        insert_statement("my_app_trip", address_entry(), rendered, @relation, written)

      assert params == ["a", written.written_at]
    end

    test "puts the joins the values read through at the end", %{written: written} do
      rendered = {[{"rank", ~s|"$a0".v|}], "LEFT JOIN x", []}

      {statement, _params} =
        insert_statement("my_app_trip", address_entry(), rendered, @relation, written)

      assert String.ends_with?(statement, ~s|= "$r0"."id" LEFT JOIN x|)
    end

    test "puts the joins the times read through after them", %{written: written} do
      rendered = {[{"rank", ~s|"$a0".v|}], "LEFT JOIN x", []}
      written = %{written | times: {%{"rank" => [~s|"$t0".t|]}, "LEFT JOIN y"}}

      {statement, _params} =
        insert_statement("my_app_trip", address_entry(), rendered, @relation, written)

      assert String.ends_with?(statement, ~s|= "$r0"."id" LEFT JOIN x LEFT JOIN y|)
    end

    test "lists the newest of its times for each column with some, and nothing for the others", %{
      written: written
    } do
      rendered =
        {[{"city", "$1::text"}, {"rank", "$2::int8"}, {"street", "$3::text"}], "",
         ["Rome", 2, "Main"]}

      times = %{"city" => ["a"], "rank" => [:migration, "b"], "street" => []}

      {statement, params} =
        insert_statement("my_app_trip", address_entry(), rendered, @relation, %{
          written
          | times: {times, ""}
        })

      created = Revisions.created_sql(~s("$r0".))
      stamp = "#{DateTime.to_unix(written.written_at, :microsecond)}::int8"

      assert statement =~
               "$4::timestamptz, jsonb_strip_nulls(" <>
                 "jsonb_build_object('city', NULLIF(COALESCE(a, #{created}), #{stamp})) || " <>
                 "jsonb_build_object('rank', " <>
                 "NULLIF(COALESCE(GREATEST(#{stamp}, b), #{created}), #{stamp}))) FROM"

      assert params == ["Rome", 2, "Main", written.written_at]
    end
  end

  describe "render_created/3" do
    @address_state {:enum, MyApp.Address, :state, [:draft, :live]}

    @referencing_count {:count, {:referencing, MyApp.Trip, :parent}}

    defp created(columns) do
      columns =
        for {kind, member, term, type} <- columns do
          %{given: true, kind: kind, member: member, value: %{term: term, type: type}}
        end

      render_created(
        %{columns: columns, skip_nil: false, target: MyApp.Address},
        MyApp.Trip,
        mapping()
      )
    end

    test "names the target's column each value goes into, a to-one's its reference" do
      assert created([
               {:attribute, {:street, :string, []}, {:name, [:title], :string}, :string},
               {:relationship, {:trip, MyApp.Trip, []}, {:name, [:id], {:reference, MyApp.Trip}},
                {:reference, MyApp.Trip}}
             ]) == {[{"street", ~s("$r0"."title")}, {"trip_id", ~s("$r0"."id")}], "", []}
    end

    test "numbers the parameters across the values" do
      concat = {:concat, [{:value, "a", :string}, {:value, "b", :string}]}

      assert created([
               {:attribute, {:street, :string, []}, concat, :string},
               {:attribute, {:city, :string, []}, {:value, "c", :string}, :string},
               {:attribute, {:rank, :integer, []}, {:value, 1, :integer}, :integer}
             ]) ==
               {[
                  {"street", "($1::text || $2::text)"},
                  {"city", "$3::text"},
                  {"rank", "$4::int8"}
                ], "", ["a", "b", "c", 1]}
    end

    test "joins a word several values use once, and gives other words aliases of their own" do
      most_common = {:most_common, {:referencing, MyApp.Trip, :parent}, :title, :string, nil}

      {values, joins, []} =
        created([
          {:attribute, {:rank, :integer, []}, @referencing_count, :integer},
          {:attribute, {:street, :string, []}, most_common, :string},
          {:attribute, {:city, :string, []}, {:coalesce, [most_common, most_common]}, :string}
        ])

      assert values == [
               {"rank", ~s|COALESCE("$a0".v, 0)|},
               {"street", ~s("$a1".v)},
               {"city", ~s|COALESCE("$a1".v, "$a1".v)|}
             ]

      assert length(String.split(joins, "LEFT JOIN")) == 3
      assert joins =~ ~s|AS "$a0" ON "$a0".k = "$r0"."id" LEFT JOIN |
      assert String.ends_with?(joins, ~s|AS "$a1" ON "$a1".k = "$r0"."id"|)
    end

    test "casts an enum of the source to the target's type" do
      member = {:state, :enum, [values: [:draft, :live]]}

      assert created([{:attribute, member, {:name, [:state], @state}, @state}]) ==
               {[
                  {"state",
                   ~s|("$r0"."state")::text::"hologram_data"."my_app_address_state_$enum"|}
                ], "", []}
    end

    test "casts an enum value once, to the target's type" do
      member = {:state, :enum, [values: [:draft, :live]]}

      assert created([{:attribute, member, {:value, :live, @address_state}, @address_state}]) ==
               {[{"state", ~s|$1::"hologram_data"."my_app_address_state_$enum"|}], "", ["live"]}
    end
  end

  describe "read_tables/3" do
    defp tables_read(term), do: read_tables(%{term: term}, MyApp.Trip, mapping())

    test "names nothing for a value of the row itself" do
      assert tables_read({:name, [:title], :string}) == []
      assert tables_read({:name, [:owner_id], {:reference, MyApp.User}}) == []
    end

    test "names nothing for a literal" do
      assert tables_read({:value, "a", :string}) == []
    end

    test "names nothing for an Elixir fn" do
      assert tables_read({:function, MyApp.Migration, :fill, [:title], :string}) == []
    end

    test "names the table a path goes through" do
      assert tables_read({:name, [:owner, :name], :string}) == ["my_app_user"]
    end

    test "names the table of the row a path reads a reference of" do
      assert tables_read({:name, [:parent, :owner_id], {:reference, MyApp.User}}) ==
               ["my_app_trip"]
    end

    test "names the table of each hop" do
      assert tables_read({:name, [:parent, :owner, :name], :string}) ==
               ["my_app_trip", "my_app_user"]
    end

    test "names a table two hops go through once" do
      assert tables_read({:name, [:parent, :parent, :title], :string}) == ["my_app_trip"]
    end

    test "names the table of the rows counted" do
      assert tables_read({:count, {:referencing, MyApp.Address, :trip}}) == ["my_app_address"]
    end

    test "names the table of the rows a most_common reads" do
      term = {:most_common, {:referencing, MyApp.Address, :trip}, :city, :string, nil}

      assert tables_read(term) == ["my_app_address"]
    end

    test "names the row's own table for the rows of it pointing at the row" do
      assert tables_read({:count, {:referencing, MyApp.Trip, :parent}}) == ["my_app_trip"]
    end

    test "names the join table of a to-many counted" do
      assert tables_read({:count, {:relationship, [:tags]}}) == ["my_app_trip_tags_$join"]
    end

    test "names the join table and the target of a to-many a most_common reads" do
      term = {:most_common, {:relationship, [:tags]}, :label, :string, nil}

      assert tables_read(term) == ["my_app_tag", "my_app_trip_tags_$join"]
    end

    test "leaves out the last hop in front of a to-many, whose row isn't read" do
      assert tables_read({:count, {:relationship, [:parent, :tags]}}) ==
               ["my_app_trip_tags_$join"]
    end

    test "names the hops before the last one in front of a to-many" do
      term = {:most_common, {:relationship, [:parent, :parent, :tags]}, :rank, :integer, nil}

      assert tables_read(term) == ["my_app_tag", "my_app_trip_tags_$join", "my_app_trip"]
    end

    test "reads the hops in front of a to-many from the given entity type" do
      term = {:count, {:relationship, [:trip, :parent, :tags]}}

      assert read_tables(%{term: term}, MyApp.Address, mapping()) ==
               ["my_app_trip_tags_$join", "my_app_trip"]
    end

    test "names what each operand of a concat reads" do
      term =
        {:concat,
         [
           {:name, [:owner, :name], :string},
           {:value, " ", :string},
           {:name, [:parent, :title], :string}
         ]}

      assert tables_read(term) == ["my_app_user", "my_app_trip"]
    end

    test "names a table two operands of a coalesce read once" do
      term =
        {:coalesce, [{:name, [:owner, :name], :string}, {:name, [:owner, :name], :string}]}

      assert tables_read(term) == ["my_app_user"]
    end

    test "names what the text of a split reads" do
      term =
        {:at, {:split, {:name, [:owner, :name], :string}, {:value, ", ", :string}},
         {:value, 1, :integer}}

      assert tables_read(term) == ["my_app_user"]
    end

    test "names what words inside other words read" do
      count = {:count, {:referencing, MyApp.Address, :trip}}
      path = {:name, [:parent, :owner, :name], :string}

      assert tables_read({:coalesce, [{:concat, [path, count]}, {:value, "a", :string}]}) ==
               ["my_app_trip", "my_app_user", "my_app_address"]
    end
  end

  describe "render_created_times/3" do
    defp created_times(term) do
      column = %{kind: :attribute, member: {:street, :string, []}, value: %{term: term}}
      created = %{columns: [column], skip_nil: false, target: MyApp.Address}

      {%{"street" => times}, ""} = render_created_times(created, MyApp.Trip, mapping())

      times
    end

    test "names the target's column each value goes into" do
      columns = [
        %{
          kind: :attribute,
          member: {:street, :string, []},
          value: %{term: {:name, [:title], :string}}
        },
        %{
          kind: :relationship,
          member: {:owner, MyApp.User, []},
          value: %{term: {:name, [:owner_id], :uuid}}
        },
        %{kind: :attribute, member: {:city, :string, []}, value: %{term: {:value, "a", :string}}}
      ]

      assert render_created_times(
               %{columns: columns, skip_nil: false, target: MyApp.Address},
               MyApp.Trip,
               mapping()
             ) ==
               {%{
                  "city" => [],
                  "owner_id" => [stored(~s("$r0"), "owner_id")],
                  "street" => [stored(~s("$r0"), "title")]
                }, ""}
    end

    test "gives the revision of each reference of a path and of the field at its end" do
      user = ~s|FROM "hologram_data"."my_app_user" AS "$r2" WHERE "$r2"."id" = "$r1"."owner_id"|
      trip = ~s|FROM "hologram_data"."my_app_trip" AS "$r1" WHERE "$r1"."id" = "$r0"."parent_id"|

      assert created_times({:name, [:parent, :owner, :name], :string}) == [
               stored(~s("$r0"), "parent_id"),
               "(SELECT #{stored(~s("$r1"), "owner_id")} #{trip})",
               "(SELECT (SELECT #{stored(~s("$r2"), "name")} #{user}) #{trip})"
             ]
    end

    test "gives the migration's for what has no revision to tell" do
      for term <- [
            {:name, [:updated_at], :datetime},
            {:name, [:server_updated_at], :datetime},
            {:count, {:referencing, MyApp.Trip, :parent}},
            {:count, {:relationship, [:tags]}},
            {:count, {:relationship, [:parent, :tags]}},
            {:most_common, {:relationship, [:tags]}, :rank, :integer, nil}
          ] do
        assert created_times(term) == [:migration]
      end
    end

    test "gives the reference's and the migration's for a path to a field with no revision" do
      assert created_times({:name, [:parent, :updated_at], :datetime}) ==
               [stored(~s("$r0"), "parent_id"), :migration]
    end

    test "joins the newest of the rows pointing at the row once, also inside an expression" do
      most_common = {:most_common, {:referencing, MyApp.Trip, :parent}, :title, :string, nil}
      column = %{kind: :attribute, member: {:street, :string, []}}

      columns = [
        Map.put(column, :value, %{term: most_common}),
        Map.merge(column, %{
          member: {:city, :string, []},
          value: %{term: {:coalesce, [most_common, {:value, "a", :string}]}}
        })
      ]

      {times, joins} =
        render_created_times(
          %{columns: columns, skip_nil: false, target: MyApp.Address},
          MyApp.Trip,
          mapping()
        )

      assert times == %{"city" => [~s|"$t0".t|], "street" => [~s|"$t0".t|]}
      assert length(String.split(joins, "LEFT JOIN")) == 2
    end
  end

  describe "render_skipped_times/3" do
    test "gives each time of the given values once, counting the row's own fields and references" do
      column = %{given: true, kind: :attribute, member: {:street, :string, []}}

      columns =
        for {term, given} <- [
              {{:name, [:title], :string}, true},
              {{:name, [:title], :string}, true},
              {{:name, [:parent, :title], :string}, true},
              {{:name, [:parent, :updated_at], :datetime}, true},
              {{:value, "a", :string}, true},
              {{:name, [:owner_id], :uuid}, false}
            ],
            do: Map.merge(column, %{given: given, value: %{term: term}})

      assert render_skipped_times(
               %{columns: columns, skip_nil: true, target: MyApp.Address},
               MyApp.Trip,
               mapping()
             ) == [
               stored(~s("$r0"), "title"),
               stored(~s("$r0"), "parent_id")
             ]
    end
  end

  describe "render_times/3" do
    @parent_time Revisions.stored_sql("'parent_id'", ~s("$r0".))
    @title_time Revisions.stored_sql("'title'", ~s("$r0".))

    defp times(term), do: render_times(%{term: term}, MyApp.Trip, mapping())

    test "gives the revision of the field read" do
      assert times({:name, [:title], :string}) == {[@title_time], ""}
    end

    test "gives the revision of the reference read" do
      assert times({:name, [:owner_id], :uuid}) ==
               {[stored(~s("$r0"), "owner_id")], ""}
    end

    test "gives none for a constant" do
      assert times({:value, "a", :string}) == {[], ""}
    end

    test "gives none for a system field no edit changes" do
      for name <- [:created_at, :id, :server_created_at] do
        assert times({:name, [name], :datetime}) == {[], ""}
      end
    end

    test "gives none for a system field an edit changes" do
      for name <- [:server_updated_at, :updated_at] do
        assert times({:name, [name], :datetime}) == {[], ""}
      end
    end

    test "gives only the revision of the row's own reference for a path" do
      for path <- [[:parent, :title], [:parent, :owner, :name], [:parent, :updated_at]] do
        assert times({:name, path, :string}) == {[@parent_time], ""}
      end
    end

    test "gives each time of a value made from several fields once" do
      title = {:name, [:title], :string}
      state = {:name, [:state], @state}

      assert times({:coalesce, [{:concat, [title, {:value, "a", :string}]}, title, state]}) ==
               {[@title_time, stored(~s("$r0"), "state")], ""}
    end

    test "gives the times of an Elixir fn's arguments" do
      assert times({:function, MyApp.Migration, :fill, [:title, :owner_id, :id], :string}) ==
               {[@title_time, stored(~s("$r0"), "owner_id")], ""}
    end

    test "joins the newest of the rows pointing at the row" do
      row = ~s("hologram_data"."my_app_trip")
      most_common = {:most_common, {:referencing, MyApp.Trip, :parent}, :title, :string, nil}

      assert times(most_common) ==
               {[~s|"$t0".t|],
                ~s|LEFT JOIN (SELECT "parent_id" AS k, MAX(GREATEST(| <>
                  ~s|#{stored(row, "parent_id")}, | <>
                  ~s|#{stored(row, "title")})) AS t | <>
                  ~s|FROM "hologram_data"."my_app_trip" WHERE "parent_id" IS NOT NULL | <>
                  ~s|GROUP BY "parent_id") AS "$t0" ON "$t0".k = "$r0"."id"|}
    end

    test "gives none for a most_common of the rows pointing at the row inside an expression" do
      most_common = {:most_common, {:referencing, MyApp.Trip, :parent}, :title, :string, nil}

      assert times({:coalesce, [most_common, {:name, [:title], :string}]}) == {[@title_time], ""}
    end

    test "gives none for a count and for a to-many" do
      for term <- [
            {:count, {:referencing, MyApp.Trip, :parent}},
            {:count, {:relationship, [:tags]}},
            {:most_common, {:relationship, [:tags]}, :rank, :integer, nil}
          ] do
        assert times(term) == {[], ""}
      end
    end

    test "gives the revision of the row's own reference for a to-many it leads to" do
      for term <- [
            {:count, {:relationship, [:parent, :tags]}},
            {:count, {:relationship, [:parent, :parent, :tags]}},
            {:most_common, {:relationship, [:parent, :tags]}, :rank, :integer, nil}
          ] do
        assert times(term) == {[@parent_time], ""}
      end
    end
  end

  describe "set_revision_sql/3" do
    test "stores the column's revision, leaving the one it has when that stays" do
      assert set_revision_sql(~s("$u"), "title", ["a", "b"]) ==
               ~s/, "$revisions" = "$u"."$revisions" || jsonb_strip_nulls(/ <>
                 "jsonb_build_object('title', " <>
                 filled_revision_sql(~s("$u"), "title", ["a", "b"]) <> "))"
    end

    test "stores nothing when there are no times" do
      assert set_revision_sql(~s("$u"), "title", []) == ""
    end
  end

  describe "sort_keys/3" do
    test "names the sort key a most_common of a string orders by" do
      term = {:most_common, {:relationship, [:tags]}, :label, :string, nil}

      assert sort_keys(%{term: term}, MyApp.Trip, mapping()) ==
               [%{op: :add_column, table: "my_app_tag", column: "label_$sort"}]
    end

    test "finds it inside another word" do
      term =
        {:coalesce,
         [{:most_common, {:relationship, [:tags]}, :label, :string, nil}, {:value, "x", :string}]}

      assert [%{column: "label_$sort"}] = sort_keys(%{term: term}, MyApp.Trip, mapping())
    end

    test "names a sort key two words order by once" do
      most_common = {:most_common, {:relationship, [:tags]}, :label, :string, nil}

      assert sort_keys(%{term: {:coalesce, [most_common, most_common]}}, MyApp.Trip, mapping()) ==
               [%{op: :add_column, table: "my_app_tag", column: "label_$sort"}]
    end

    test "names nothing for a value with no sort key" do
      term = {:most_common, {:relationship, [:tags]}, :rank, :integer, nil}

      assert sort_keys(%{term: term}, MyApp.Trip, mapping()) == []
    end
  end
end
