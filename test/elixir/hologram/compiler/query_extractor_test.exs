defmodule Hologram.Compiler.QueryExtractorTest do
  use Hologram.Test.BasicCase, async: true
  use Hologram.DB

  import Hologram.Compiler.QueryExtractor

  alias Hologram.Commons.PLT
  alias Hologram.Commons.TestUtils
  alias Hologram.Query
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module146
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module147
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module148
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module150
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module152
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module55
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module64
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module74
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module75
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module76
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module77
  alias Hologram.Test.Fixtures.Entity.Module33, as: Entity33
  alias Hologram.Test.Fixtures.Entity.Module36, as: Entity36
  alias Hologram.Test.Fixtures.Entity.Module43, as: Entity43
  alias Hologram.Test.Fixtures.Entity.Module64, as: Entity64
  alias Hologram.Test.Fixtures.Policy.Readers.Module18, as: ReadersReport

  # A frame opens with the application it came from, which carries the framework's version - the
  # one part of an expected message that cannot be spelled out and stay true across a release.
  @app "(hologram #{Application.spec(:hologram, :vsn)})"

  # Started once for the file: the IR PLT the walks read, which fills as they ask for modules.
  setup_all do
    [ir_plt: PLT.start()]
  end

  defp source_line(path, needle) do
    path
    |> File.read!()
    |> String.split("\n")
    |> Enum.find_index(&String.contains?(&1, needle))
    |> Kernel.+(1)
  end

  describe "derived_definition/3" do
    test "follows a query builder called as the whole body", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Entity36, :unread_count, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  cardinality: :count,
                  entity: Entity33,
                  filter: [{:created_at, :>, {:attribute, {:outer, 1, :last_read_at}}}],
                  source: {Entity36, [:channel, :messages]}
                }}

      assert read_modules == [Module53]
    end

    test "follows a query builder assigning a stage to the wildcard", %{ir_plt: ir_plt} do
      {definition, _read_modules} = derived_definition(Module142, :wildcard_bound, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  cardinality: :count,
                  entity: Entity33,
                  source: {Entity36, [:channel, :messages]}
                }}
    end

    test "refuses a call of an undefined function on values the build knows", %{ir_plt: ir_plt} do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_141.ex"
      line = source_line(fixture, "wrap_term(String).not_a_function(1)")

      expected_msg =
        normalize_newlines("""
        #{fixture}:#{line}: derived field :undefined_native in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 calls undefined function String.not_a_function/1

            #{@app} #{fixture}:#{line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.undefined_native/1
            #{@app} lib/my_app/member.ex:55: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :undefined_native, ir_plt)
      end
    end

    test "refuses a call on a value that is no module", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :not_a_module_target in .+ calls not_a_function\/1 on "x", which is not a module/,
                   fn -> derived_definition(Module142, :not_a_module_target, ir_plt) end
    end

    # The function the builder calls exists, so what it raises is its own.
    test "leaves alone an undefined function a defined function calls", %{ir_plt: ir_plt} do
      assert_raise UndefinedFunctionError, ~r/String\.not_a_function\/1/, fn ->
        derived_definition(Module142, :undefined_inside_native, ir_plt)
      end
    end

    # Nothing binds the value, but the code still runs it.
    test "refuses an invalid stage assigned to the wildcard", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :wildcard_invalid in .+ builds an invalid query - unknown attribute :nonexistent/,
                   fn -> derived_definition(Module142, :wildcard_invalid, ir_plt) end
    end

    test "follows a query builder piped into a stage", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Entity36, :recent_unread, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  filter: [{:created_at, :>, {:attribute, {:outer, 1, :last_read_at}}}],
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 5
                }}

      assert read_modules == [Module53]
    end

    test "follows the query builders a query builder calls", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Entity36, :unread_through_helper, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  filter: [{:created_at, :>, {:attribute, {:outer, 1, :last_read_at}}}],
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]}
                }}

      assert read_modules == [Module53, Module55]
    end

    test "reports a module whose function a query builder runs", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Module76, :capped, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 2
                }}

      assert read_modules == [Module74, Module75]
    end

    test "gives a query builder a struct with its server-only defaults", %{ir_plt: ir_plt} do
      for name <- [:attribute_struct, :literal_struct] do
        {definition, read_modules} = derived_definition(Module148, name, ir_plt)

        assert definition ==
                 {:query,
                  %Query{
                    entity: Entity33,
                    sort: [position: :asc, id: :asc],
                    source: {Entity36, [:channel, :messages]},
                    take: 2
                  }}

        assert read_modules == [Module147, ReadersReport]
      end
    end

    test "refuses a struct built of a field of the row", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r"derived field :row_struct in .+Module148 passes a field of the row to Enum.reduce/3",
                   fn -> derived_definition(Module148, :row_struct, ir_plt) end
    end

    test "reports a module whose function a closure inside a query builder runs", %{
      ir_plt: ir_plt
    } do
      {_definition, read_modules} = derived_definition(Module76, :capped_in_closure, ir_plt)

      assert read_modules == [Module74, Module75]
    end

    test "reads a chain of related rows two hops deep inside a query builder", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Entity36, :member_messages, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:member, :channel, :messages]}
                }}

      assert read_modules == [Module53]
    end

    test "takes the clause of a query builder a known argument matches", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Module54, :forked, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 2
                }}

      assert read_modules == [Module53]
    end

    test "follows a query builder of the entity type's own", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Entity43, :recent, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity43, [:channel, :messages]},
                  take: 2
                }}

      assert read_modules == [Entity43]
    end

    test "follows a private query builder of the entity type's own", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Entity43, :unread, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  filter: [{:created_at, :>, {:attribute, {:outer, 1, :last_read_at}}}],
                  sort: [position: :asc, id: :asc],
                  source: {Entity43, [:channel, :messages]}
                }}

      assert read_modules == [Entity43]
    end

    test "follows a query builder of the entity type's own piped into a stage", %{
      ir_plt: ir_plt
    } do
      {definition, read_modules} = derived_definition(Entity43, :piped_recent, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity43, [:channel, :messages]},
                  take: 1
                }}

      assert read_modules == [Entity43]
    end

    test "follows a query builder called inside query(...)", %{ir_plt: ir_plt} do
      {definition, read_modules} = derived_definition(Entity64, :latest, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  filter: [{:position, :>, 1}],
                  sort: [position: :asc, id: :asc],
                  source: {Entity64, [:channel, :messages]},
                  take: 2
                }}

      assert read_modules == [Entity64]
    end

    test "follows a query builder of the entity type's own named like a query stage", %{
      ir_plt: ir_plt
    } do
      {definition, read_modules} = derived_definition(Entity64, :skipped, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity64, [:channel, :messages]},
                  take: 2
                }}

      assert read_modules == [Entity64]
    end

    test "raises on a query builder of the entity type's own returning a value", %{
      ir_plt: ir_plt
    } do
      expected_msg =
        normalize_newlines("""
        lib/my_app/member.ex:7: derived field :counted in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module77 calls Hologram.Test.Fixtures.Compiler.QueryExtractor.Module77.message_total/1, which returns 3 - a builder builds a query, and a value computed from fields is written in the derived field's own body

            #{@app} lib/my_app/member.ex:7: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module77.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module77, :counted, ir_plt)
      end
    end

    test "raises on a query builder of the entity type's own reading every row of a type", %{
      ir_plt: ir_plt
    } do
      expected_msg =
        normalize_newlines("""
        lib/my_app/member.ex:9: derived field :every_message in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module77 builds an invalid definition - a derived field's query starts from a relationship of the row, got a query of every Hologram.Test.Fixtures.Entity.Module33 - read the rows through an argument naming the relationship

            #{@app} lib/my_app/member.ex:9: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module77.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module77, :every_message, ir_plt)
      end
    end

    test "raises on a query builder guard reading a field of the row", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        lib/my_app/member.ex:7: derived field :guarded in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module64 branches on a field of the row - a derived field's definition is one query, built before any row is read

            #{@app} lib/my_app/member.ex:7: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module64.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module64, :guarded, ir_plt)
      end
    end

    test "raises on a branch on a field of the row", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:10: derived field :branched in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 branches on a field of the row - a derived field's definition is one query, built before any row is read

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:10: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.by_flag/2
            #{@app} lib/my_app/member.ex:7: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :branched, ir_plt)
      end
    end

    test "raises on a query builder clause chosen by a field of the row", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        lib/my_app/member.ex:15: derived field :dispatched in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 branches on a field of the row - a derived field's definition is one query, built before any row is read

            #{@app} lib/my_app/member.ex:15: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :dispatched, ir_plt)
      end
    end

    test "raises on a field of the row passed to Elixir", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:17: derived field :capitalized in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 passes a field of the row to String.capitalize/1 - a field of the row reaches query stages and query builders only

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:17: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.capitalized/1
            #{@app} lib/my_app/member.ex:9: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :capitalized, ir_plt)
      end
    end

    test "raises on a query builder returning a value", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        lib/my_app/member.ex:13: derived field :counted in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 calls Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.message_total/1, which returns 3 - a builder builds a query, and a value computed from fields is written in the derived field's own body

            #{@app} lib/my_app/member.ex:13: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :counted, ir_plt)
      end
    end

    test "raises on a query builder given no field returning a value", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        lib/my_app/member.ex:11: derived field :constant in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 calls Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.constant/0, which returns 5 - a builder builds a query, and a value computed from fields is written in the derived field's own body

            #{@app} lib/my_app/member.ex:11: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :constant, ir_plt)
      end
    end

    test "raises on a dot on a field of the row holding a value", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:25: derived field :dotted in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 reads length off the :nickname field of the row, which holds a value - a path goes through relationships

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:25: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.length_of/1
            #{@app} lib/my_app/member.ex:17: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :dotted, ir_plt)
      end
    end

    test "raises on a path a related row does not declare", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:33: derived field :missing in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 builds an invalid definition - member.nothing names :nothing, which is not a field of Hologram.Test.Fixtures.Entity.Module34

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:33: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.missing/1
            #{@app} lib/my_app/member.ex:25: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :missing, ir_plt)
      end
    end

    test "raises on a path through a set to one row", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:39: derived field :senders in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 builds an invalid definition - channel.messages.channel reads through a set to one value per row of it - a derived field reads a set's rows with a query, or one value of the row through to-one relationships

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:39: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.senders/1
            #{@app} lib/my_app/member.ex:27: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :senders, ir_plt)
      end
    end

    test "raises on a recursive query builder", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:27: derived field :looping in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54 recursively calls Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.looping/1 - recursive helpers can't be resolved at build time

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_53.ex:27: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module53.looping/1
            #{@app} lib/my_app/member.ex:23: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module54.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module54, :looping, ir_plt)
      end
    end

    # The row decides which key the map holds, so the build can't tell whether the guard holds.
    test "refuses a guard reading a map keyed by a field of the row", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :keyed_by_field in .+ branches on a field of the row/,
                   fn -> derived_definition(Module142, :keyed_by_field, ir_plt) end
    end

    # The field is nil on some rows, and on those it's the key read.
    test "refuses a read of a map keyed by a field of the row", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :keyed_read in .+ reads nil off a map keyed by a field of the row/,
                   fn -> derived_definition(Module142, :keyed_read, ir_plt) end
    end

    test "refuses a function reading a field of the row handed to a call the build runs", %{
      ir_plt: ir_plt
    } do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_145.ex"
      line = source_line(fixture, "Enum.uniq_by(fn x -> if x == 1, do: first")

      assert_raise Hologram.CompileError,
                   ~r/#{fixture}:#{line}: derived field :closure_reading_fields in .+ passes a field of the row to Enum\.uniq_by\/2/,
                   fn -> derived_definition(Module146, :closure_reading_fields, ir_plt) end
    end

    # Two functions holding equal values are equal, so the count depends on the row.
    test "refuses functions holding fields of the row compared by a call the build runs", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :closures_compared in .+ passes a field of the row to Enum\.uniq\/1/,
                   fn -> derived_definition(Module146, :closures_compared, ir_plt) end
    end

    test "refuses a function naming a field of the row on a path it doesn't take", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :field_on_path_not_taken in .+ passes a field of the row to Enum\.map\/2/,
                   fn -> derived_definition(Module146, :field_on_path_not_taken, ir_plt) end
    end

    test "refuses a function returning a field of the row it made itself", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :closure_making_field in .+ returns a field of the row from a function handed to another call/,
                   fn -> derived_definition(Module146, :closure_making_field, ir_plt) end
    end

    # The inner functions capture nothing, so they're equal, whatever x the outer one was given.
    test "keeps only what a function names, so equal functions compare equal", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module146, :closures_from_one_fn, ir_plt)

      assert query.take == 1
    end

    test "gives equal remote captures made on two lines", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :captures_on_two_lines, ir_plt)

      assert query.take == 1
    end

    test "gives a capture of a computed module equal to one naming the module", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :computed_module, ir_plt)

      assert query.take == 1
    end

    test "gives a function made inside another one equal to one made outside it", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} = derived_definition(Module152, :fn_made_inside_fn, ir_plt)

      assert query.take == 1
    end

    test "gives a remote capture equal to one a helper the build runs made", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :made_by_helper, ir_plt)

      assert query.take == 1
    end

    test "gives a remote capture made in the field's own clause equal to one in a query builder",
         %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :made_in_own_clause, ir_plt)

      assert query.take == 1
    end

    test "refuses a capture of an undefined function where it's made", %{ir_plt: ir_plt} do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_151.ex"
      line = source_line(fixture, "&module.not_a_function/1")

      assert_raise Hologram.CompileError,
                   ~r/#{fixture}:#{line}: derived field :undefined in .+ calls undefined function String\.not_a_function\/1/,
                   fn -> derived_definition(Module152, :undefined, ir_plt) end
    end

    test "refuses a capture of a computed module that is no module", %{ir_plt: ir_plt} do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_151.ex"
      line = source_line(fixture, "&module.not_a_module_fun/1")

      assert_raise Hologram.CompileError,
                   ~r/#{fixture}:#{line}: derived field :not_a_module in .+ captures not_a_module_fun\/1 of "x", which is not a module/,
                   fn -> derived_definition(Module152, :not_a_module, ir_plt) end
    end

    test "reports the module of a captured function nothing calls", %{ir_plt: ir_plt} do
      {_definition, read_modules} = derived_definition(Module152, :read_module, ir_plt)

      assert read_modules == [TestUtils, Module151]
    end

    test "gives equal functions of one fn made on two lines when they hold equal values", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} = derived_definition(Module152, :fn_on_two_lines, ir_plt)

      assert query.take == 2
    end

    test "compares the values functions hold as == does", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :equal_values, ir_plt)

      assert query.take == 1
    end

    test "tells apart two fns with the same text on one line", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :fns_on_one_line, ir_plt)

      assert query.take == 2
    end

    test "tells apart two fns with the same text on one line bound to variables", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :bound_fns_on_one_line, ir_plt)

      assert query.take == 2
    end

    test "tells apart fns with the same text on one line in two clauses of a function", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :fns_in_two_clauses, ir_plt)

      assert query.take == 2
    end

    test "tells apart two fns with the same text on one line inside another fn", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :fns_in_fn, ir_plt)

      assert query.take == 2
    end

    # Elixir makes a fn of its own of each.
    test "tells apart two captures of a macro on one line", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :macro_captures, ir_plt)

      assert query.take == 2
    end

    test "gives equal local captures made on two lines", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :local_captures, ir_plt)

      assert query.take == 1
    end

    test "gives a local capture made in the field's own clause equal to one in a query builder",
         %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :local_capture_in_own_clause, ir_plt)

      assert query.take == 1
    end

    test "gives equal captures of a query stage made on two lines", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :stage_captures, ir_plt)

      assert query.take == 1
    end

    test "puts equal functions made on two lines under one map key", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :map_keys, ir_plt)

      assert query.take == 1
    end

    test "refuses comparing the order of two functions", %{ir_plt: ir_plt} do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_151.ex"
      line = source_line(fixture, "if first < second, do: 1, else: 2")

      assert_raise Hologram.CompileError,
                   ~r/#{fixture}:#{line}: derived field :compared_functions in .+ orders functions with :erlang\.<\/2/,
                   fn -> derived_definition(Module152, :compared_functions, ir_plt) end
    end

    test "refuses comparing the order of two maps with one function key each", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :compared_maps in .+ orders functions with :erlang\.<\/2/,
                   fn -> derived_definition(Module152, :compared_maps, ir_plt) end
    end

    test "refuses comparing the order of two functions in a guard", %{ir_plt: ir_plt} do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_151.ex"
      line = source_line(fixture, "lesser_count(wrap(1), wrap(2))")

      assert_raise Hologram.CompileError,
                   ~r/#{fixture}:#{line}: derived field :functions_in_guard in .+ orders functions with :erlang\.<\/2/,
                   fn -> derived_definition(Module152, :functions_in_guard, ir_plt) end
    end

    test "refuses comparing the order of two functions in a guard when the other one is false", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :functions_in_guard_before_false_one in .+ orders functions with :erlang\.<\/2/,
                   fn ->
                     derived_definition(Module152, :functions_in_guard_before_false_one, ir_plt)
                   end
    end

    test "takes a clause whose first guard is true when the second one orders functions", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :functions_in_guard_after_true_one, ir_plt)

      assert query.take == 1
    end

    test "takes a clause whose second guard is true when the first one orders functions", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :functions_in_guard_before_true_one, ir_plt)

      assert query.take == 1
    end

    test "refuses picking the greater of two functions", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :greater_function in .+ orders functions with :erlang\.max\/2/,
                   fn -> derived_definition(Module152, :greater_function, ir_plt) end
    end

    test "refuses picking the greatest of a list of functions", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :greatest_function in .+ orders functions with Enum\.max\/1/,
                   fn -> derived_definition(Module152, :greatest_function, ir_plt) end
    end

    test "refuses picking the least and the greatest of a list of functions", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :least_and_greatest_function in .+ orders functions with Enum\.min_max\/1/,
                   fn -> derived_definition(Module152, :least_and_greatest_function, ir_plt) end
    end

    test "refuses sorting functions", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :sorted_functions in .+ orders functions with Enum\.sort\/1/,
                   fn -> derived_definition(Module152, :sorted_functions, ir_plt) end
    end

    test "refuses sorting functions with an Erlang function", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :sorted_by_erlang in .+ orders functions with :lists\.usort\/1/,
                   fn -> derived_definition(Module152, :sorted_by_erlang, ir_plt) end
    end

    test "refuses sorting functions in descending order", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :sorted_descending in .+ orders functions with Enum\.sort\/2/,
                   fn -> derived_definition(Module152, :sorted_descending, ir_plt) end
    end

    test "refuses sorting a captured query stage among remote captures", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :sorted_stage_capture in .+ orders functions with Enum\.sort\/1/,
                   fn -> derived_definition(Module152, :sorted_stage_capture, ir_plt) end
    end

    test "refuses a call reading the order of a map keyed by functions", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :keyed_by_functions in .+ passes a map with functions in its keys to :maps\.values\/1/,
                   fn -> derived_definition(Module152, :keyed_by_functions, ir_plt) end
    end

    test "reads the size of a set of functions", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :function_set, ir_plt)

      assert query.take == 2
    end

    test "counts a list of maps keyed by functions", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :size_of_list_of_maps_keyed_by_functions, ir_plt)

      assert query.take == 1
    end

    test "picks a map keyed by functions from a list", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :last_map_keyed_by_functions, ir_plt)

      assert query.take == 2
    end

    test "reads the size of a map keyed by functions", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :size_of_map_keyed_by_functions, ir_plt)

      assert query.take == 2
    end

    test "reads the type and size of a map keyed by functions in a guard", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :map_in_guard, ir_plt)

      assert query.take == 2
    end

    test "sorts tuples holding functions when their other elements decide the order", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} = derived_definition(Module152, :sorted_tuples, ir_plt)

      assert query.take == 1
    end

    test "sorts equal functions", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :sorted_equal_functions, ir_plt)

      assert query.take == 2
    end

    test "sorts a fn before a remote capture", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :sorted_capture_and_fn, ir_plt)

      assert query.take == 1
    end

    test "picks the greatest value when only lesser ones differ by a function", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :functions_tied_below_greatest, ir_plt)

      assert query.take == 2
    end

    test "runs a call given a keyword list holding functions", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :functions_in_keywords, ir_plt)

      assert query.take == 2
    end

    test "reads an option next to a map keyed by functions", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :nested_map_in_keywords, ir_plt)

      assert query.take == 3
    end

    test "sorts by a mapper and a sorter", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :sorted_by_functions, ir_plt)

      assert query.take == 2
    end

    test "refuses comparing a followed function with the same one real code made", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :same_fn_by_real_code in .+ passes two functions made in \S+Module151\.wrap\/1 to Enum\.uniq\/1/,
                   fn -> derived_definition(Module152, :same_fn_by_real_code, ir_plt) end
    end

    test "refuses comparing a followed function with the same one real code made in a guard", %{
      ir_plt: ir_plt
    } do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_151.ex"
      line = source_line(fixture, "equal_count(__MODULE__.wrap(1), wrap(1))")

      assert_raise Hologram.CompileError,
                   ~r/#{fixture}:#{line}: derived field :same_fn_in_guard in .+ passes two functions made in \S+Module151\.wrap\/1 to :erlang\.==\/2/,
                   fn -> derived_definition(Module152, :same_fn_in_guard, ir_plt) end
    end

    test "refuses comparing a followed function with the same one real code made in a function head",
         %{ir_plt: ir_plt} do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_151.ex"
      line = source_line(fixture, "same_count(__MODULE__.wrap(1), wrap(1))")

      assert_raise Hologram.CompileError,
                   ~r/#{fixture}:#{line}: derived field :same_fn_in_head in .+ passes two functions made in \S+Module151\.wrap\/1 to a function head comparing them/,
                   fn -> derived_definition(Module152, :same_fn_in_head, ir_plt) end
    end

    test "refuses a map keyed by a followed function and the same one real code made", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :same_fn_in_keys in .+ passes two functions made in \S+Module151\.wrap\/1 to :erlang\.map_size\/1/,
                   fn -> derived_definition(Module152, :same_fn_in_keys, ir_plt) end
    end

    test "refuses comparing a local capture with the same one real code made", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :same_capture_by_real_code in .+ passes two captures of \S+Module151\.wrap\/1 to Enum\.uniq\/1/,
                   fn -> derived_definition(Module152, :same_capture_by_real_code, ir_plt) end
    end

    test "refuses comparing a captured query stage with the same one real code made", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :same_stage_capture_by_real_code in .+ passes two captures of Hologram\.Query\.Stage\.count\/1 to Enum\.uniq\/1/,
                   fn ->
                     derived_definition(Module152, :same_stage_capture_by_real_code, ir_plt)
                   end
    end

    test "tells a followed function from one real code made in another function", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :other_fn_by_real_code, ir_plt)

      assert query.take == 2
    end

    test "tells a followed function from one of another arity real code made in the same function",
         %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :other_arity_by_real_code, ir_plt)

      assert query.take == 2
    end

    test "merges keywords sharing the functions a followed call and real code made", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} = derived_definition(Module152, :merged_keywords, ir_plt)

      assert query.take == 31
    end

    test "merges maps sharing the functions a followed call and real code made", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :merged_maps, ir_plt)

      assert query.take == 31
    end

    test "reads concatenated keywords sharing the functions a followed call and real code made",
         %{
           ir_plt: ir_plt
         } do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :concatenated_keywords, ir_plt)

      assert query.take == 31
    end

    test "reads a map with a default sharing a function a followed call and real code made", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :option_with_default, ir_plt)

      assert query.take == 2
    end

    test "refuses comparing keywords sharing the functions a followed call and real code made", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :compared_keywords in .+ passes two .+ to Keyword\.equal\?\/2/,
                   fn -> derived_definition(Module152, :compared_keywords, ir_plt) end
    end

    test "refuses merging maps keyed by a followed function and the same one real code made", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :merged_maps_keyed_by_functions in .+ passes two functions made in \S+Module151\.wrap\/1 to :maps\.merge\/2/,
                   fn ->
                     derived_definition(Module152, :merged_maps_keyed_by_functions, ir_plt)
                   end
    end

    test "locates a refusal in a function on the stack of the call running it", %{ir_plt: ir_plt} do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_151.ex"
      fn_line = source_line(fixture, "fn opts -> Map.new(opts).missing end")
      run_line = source_line(fixture, "|> Enum.map(function)")
      call_line = source_line(fixture, "run_function(function, [%{missing: 1}")

      expected_msg =
        normalize_newlines("""
        #{fixture}:#{fn_line}: derived field :refusal_in_fn in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module152 reads field :missing off a value that has no such field - known fields: :limit

            #{@app} #{fixture}:#{fn_line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151.missing_reader/0
            #{@app} #{fixture}:#{run_line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151.run_function/2
            #{@app} #{fixture}:#{call_line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151.refusal_in_fn/1
            #{@app} lib/my_app/member.ex:68: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module152.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module152, :refusal_in_fn, ir_plt)
      end
    end

    test "locates a refusal in a part of a function with no line of its own at the function", %{
      ir_plt: ir_plt
    } do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_151.ex"
      fn_line = source_line(fixture, "fn last ->")
      run_line = source_line(fixture, "|> Enum.map(function)")
      call_line = source_line(fixture, "run_function(function, [1, 2])")

      expected_msg =
        normalize_newlines("""
        #{fixture}:#{fn_line}: derived field :refusal_in_fn_part_without_line in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module152 uses Hologram.Compiler.IR.Comprehension - the construct is not resolvable at build time yet

            #{@app} #{fixture}:#{fn_line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151.value_lister/0
            #{@app} #{fixture}:#{run_line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151.run_function/2
            #{@app} #{fixture}:#{call_line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151.refusal_in_fn_part_without_line/1
            #{@app} lib/my_app/member.ex:69: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module152.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module152, :refusal_in_fn_part_without_line, ir_plt)
      end
    end

    # A capture is equal to any other of its function, so it holds no line of its own.
    test "locates a refusal of a captured function's arguments where the capture is called", %{
      ir_plt: ir_plt
    } do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_153.ex"
      line = source_line(fixture, "|> Enum.map(function)")

      assert_raise Hologram.CompileError,
                   ~r/#{fixture}:#{line}: derived field :refusal_in_capture in .+ calls .+Module151\.only_one\/1 with 2, which no clause matches/,
                   fn -> derived_definition(Module152, :refusal_in_capture, ir_plt) end
    end

    test "follows a helper called inside a function given to the same helper", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :nested_helper, ir_plt)

      assert query.take == 5
    end

    test "follows a helper calling one that's already running", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :reentered_helper, ir_plt)

      assert query.take == 4
    end

    test "follows a helper called again once by the function it runs", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :reentry_ending_after_one_round, ir_plt)

      assert query.take == 7
    end

    test "follows a function wrapped twice at one place", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :wrapped_twice, ir_plt)

      assert query.take == 1
    end

    test "follows a function wrapped forty times at one place", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :wrapped_forty_times, ir_plt)

      assert query.take == 1
    end

    test "follows a function used inside its own argument", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :reused_in_its_argument, ir_plt)

      assert query.take == 1
    end

    test "follows a function used inside an equal one made at another place", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module152, :reused_from_two_places, ir_plt)

      assert query.take == 1
    end

    test "follows a function called twice when its helper makes an equal one", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module152, :called_twice, ir_plt)

      assert query.take == 3
    end

    test "refuses a helper calling itself through a capture for one round", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :capture_ending_after_one_round in .+ recursively calls .+Module154\.count_down\/1/,
                   fn ->
                     derived_definition(Module152, :capture_ending_after_one_round, ir_plt)
                   end
    end

    test "refuses a helper calling itself through a capture for three rounds", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :capture_ending_after_three_rounds in .+ recursively calls .+Module154\.count_down\/1/,
                   fn ->
                     derived_definition(Module152, :capture_ending_after_three_rounds, ir_plt)
                   end
    end

    test "doesn't refuse a function for a helper that made an equal one in an earlier build", %{
      ir_plt: ir_plt
    } do
      derived_definition(Module152, :making_picker, ir_plt)

      {{:query, query}, _read_modules} =
        derived_definition(Module152, :nested_same_fn_alone, ir_plt)

      assert query.take == 2
    end

    # A known limit: there's no loop here, and the walk built it when functions held the stack they were
    # made on. The function runs inside another one of its fn, and the helper it calls made an equal one.
    test "refuses a function run inside another one of its fn when it calls a helper that made an equal one",
         %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :nested_same_fn in .+ recursively calls .+Module154\.make_or_same\/1/,
                   fn -> derived_definition(Module152, :nested_same_fn, ir_plt) end
    end

    # The timeout is for a walk that follows the loop instead of refusing it.
    @tag timeout: 10_000
    test "refuses an endless loop through a fn written in the helper it calls", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_fn in .+ recursively calls .+Module154\.loop\/1/,
                   fn -> derived_definition(Module152, :endless_fn, ir_plt) end
    end

    @tag timeout: 10_000
    test "refuses an endless loop through a fn and another helper", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_through_helper in .+ recursively calls .+Module154\.ping\/1/,
                   fn -> derived_definition(Module152, :endless_through_helper, ir_plt) end
    end

    @tag timeout: 10_000
    test "refuses an endless loop through a capture made outside it", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_capture in .+ recursively calls .+Module154\.step\/1/,
                   fn -> derived_definition(Module152, :endless_capture, ir_plt) end
    end

    @tag timeout: 10_000
    test "refuses an endless loop capturing a new value each round", %{ir_plt: ir_plt} do
      error =
        assert_raise Hologram.CompileError,
                     ~r/derived field :endless_through_two_helpers in .+ recursively calls .+Module154\./,
                     fn -> derived_definition(Module152, :endless_through_two_helpers, ir_plt) end

      listed_functions =
        Enum.map(error.stack, fn {_module, function, _arity, _location} -> function end)

      assert listed_functions == [
               :count_odd,
               :apply_one,
               :count_odd,
               :count_even,
               :apply_one,
               :count_even,
               :endless_through_two_helpers,
               :__derived_definition__
             ]
    end

    @tag timeout: 10_000
    test "refuses an endless loop doubling its value each round", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_doubling in .+ recursively calls .+Module154\.double_even\/1/,
                   fn -> derived_definition(Module152, :endless_doubling, ir_plt) end
    end

    @tag timeout: 10_000
    test "refuses an endless loop doubling its value through three helpers", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_through_three_helpers in .+ recursively calls .+Module154\.double_first\/1/,
                   fn -> derived_definition(Module152, :endless_through_three_helpers, ir_plt) end
    end

    @tag timeout: 10_000
    test "refuses an endless loop calling a function kept from an earlier field", %{
      ir_plt: ir_plt
    } do
      derived_definition(Module152, :keeping_function, ir_plt)

      assert_raise Hologram.CompileError,
                   ~r/derived field :kept_function in .+ recursively calls .+Module154\.step_calling_kept_function\/1/,
                   fn -> derived_definition(Module152, :kept_function, ir_plt) end
    end

    @tag timeout: 10_000
    test "refuses an endless loop through a capture also written outside it", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_through_capture_written_twice in .+ recursively calls .+Module154\.restart\/1/,
                   fn ->
                     derived_definition(Module152, :endless_through_capture_written_twice, ir_plt)
                   end
    end

    @tag timeout: 10_000
    test "refuses an endless loop through a capture also written outside it, with a new value each round",
         %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_through_counting_capture_written_twice in .+ recursively calls .+Module154\.counting_restart\/1/,
                   fn ->
                     derived_definition(
                       Module152,
                       :endless_through_counting_capture_written_twice,
                       ir_plt
                     )
                   end
    end

    @tag timeout: 10_000
    test "refuses an endless loop in another process through a function made in the walk's own",
         %{
           ir_plt: ir_plt
         } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_across_processes in .+ runs a function in another process/,
                   fn -> derived_definition(Module152, :endless_across_processes, ir_plt) end
    end

    # The equal function is made where other helpers run than where the looping one was made.
    @tag timeout: 10_000
    test "refuses an endless loop in another process when an equal function was made there", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_across_processes_with_equal_functions in .+ runs a function in another process/,
                   fn ->
                     derived_definition(
                       Module152,
                       :endless_across_processes_with_equal_functions,
                       ir_plt
                     )
                   end
    end

    # The first build keeps the function, the second one calls it.
    @tag timeout: 10_000
    test "refuses an endless loop through a function kept from an earlier build", %{
      ir_plt: ir_plt
    } do
      derived_definition(Module152, :endless_through_kept_function, ir_plt)

      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_through_kept_function in .+ recursively calls .+Module154\.call_kept_function\/1/,
                   fn -> derived_definition(Module152, :endless_through_kept_function, ir_plt) end
    end

    # The second build also makes an equal function, outside the loop.
    @tag timeout: 10_000
    test "refuses an endless loop through a function kept from an earlier build when an equal one was made",
         %{ir_plt: ir_plt} do
      derived_definition(Module152, :endless_through_kept_function_with_equal_one, ir_plt)

      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_through_kept_function_with_equal_one in .+ recursively calls .+Module154\.call_kept_function\/1/,
                   fn ->
                     derived_definition(
                       Module152,
                       :endless_through_kept_function_with_equal_one,
                       ir_plt
                     )
                   end
    end

    @tag timeout: 10_000
    test "refuses an endless loop in another process", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_in_another_process in .+ runs a function in another process/,
                   fn -> derived_definition(Module152, :endless_in_another_process, ir_plt) end
    end

    @tag timeout: 10_000
    test "refuses an endless loop at once when a helper the build runs rescues the refusal", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :endless_rescued in .+ recursively calls .+Module154\.rescued_/,
                   fn -> derived_definition(Module152, :endless_rescued, ir_plt) end
    end

    # The timeout is for a walk that goes on after the refusal, calling 2^40 functions.
    @tag timeout: 10_000
    test "refuses at once a call many functions deep when a helper the build runs rescues the refusal",
         %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :refused_forty_calls_deep in .+ calls .+Module154\.only_zero\/1 with 1, which no clause matches/,
                   fn -> derived_definition(Module152, :refused_forty_calls_deep, ir_plt) end
    end

    # The task is linked to the process running the walk, which crashes with it.
    @tag :capture_log
    test "names the other process when it refuses a nested function in a linked task", %{
      ir_plt: ir_plt
    } do
      {pid, ref} =
        spawn_monitor(fn -> derived_definition(Module152, :wrapped_in_failing_task, ir_plt) end)

      assert_receive {:DOWN, ^ref, :process, ^pid, {%Hologram.CompileError{} = error, _stack}},
                     5_000

      assert Exception.message(error) =~
               ~r/derived field :wrapped_in_failing_task in .+ runs a function in another process/
    end

    test "reads a value holding an improper list", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module146, :improper_list, ir_plt)

      assert query.take == 1
    end

    test "refuses a branch on strings joined from fields of the row", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :computed_joined in .+ passes a field of the row to :erlang\.==\/2/,
                   fn -> derived_definition(Module146, :computed_joined, ir_plt) end
    end

    test "refuses a branch on a value a condition on the row picks", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :computed_picked in .+ passes a field of the row to :erlang\.==\/2/,
                   fn -> derived_definition(Module146, :computed_picked, ir_plt) end
    end

    test "refuses a branch on whether a condition on the row holds", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :computed_condition in .+ branches on a field of the row/,
                   fn -> derived_definition(Module146, :computed_condition, ir_plt) end
    end

    # The picked key can be the one read, so the value depends on the row.
    test "refuses a read of a map keyed by a value a condition on the row picks", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :computed_key in .+ reads :limit off a map keyed by a field of the row/,
                   fn -> derived_definition(Module146, :computed_key, ir_plt) end
    end

    test "decides an anonymous function's guard on its argument", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module146, :guard_held, ir_plt)

      assert query.take == 5

      assert_raise Hologram.CompileError,
                   ~r/derived field :guard_on_argument in .+ calls an anonymous function with 1, which no clause matches - the code raises FunctionClauseError there/,
                   fn -> derived_definition(Module146, :guard_on_argument, ir_plt) end
    end

    test "decides an anonymous function's guard on a value from outside it", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} =
        derived_definition(Module146, :guard_on_outer_value_held, ir_plt)

      assert query.take == 5

      assert_raise Hologram.CompileError,
                   ~r/derived field :guard_on_outer_value in .+ calls an anonymous function with 1, which no clause matches/,
                   fn -> derived_definition(Module146, :guard_on_outer_value, ir_plt) end
    end

    test "decides an anonymous function's literal parameter", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module146, :literal_param_matched, ir_plt)

      assert query.take == 5

      assert_raise Hologram.CompileError,
                   ~r/derived field :literal_param in .+ calls an anonymous function with 2, which no clause matches/,
                   fn -> derived_definition(Module146, :literal_param, ir_plt) end
    end

    test "decides an anonymous function's repeated parameter", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module146, :repeated_param_equal, ir_plt)

      assert query.take == 5

      assert_raise Hologram.CompileError,
                   ~r/derived field :repeated_param in .+ calls an anonymous function with 1, 2, which no clause matches/,
                   fn -> derived_definition(Module146, :repeated_param, ir_plt) end
    end

    test "keeps the last value of equal map keys when the literal key is last", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module146, :map_equal_keys_literal_last, ir_plt)

      assert query.take == 3
    end

    test "keeps the last value of equal map keys when the variable key is last", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module146, :map_equal_keys_variable_last, ir_plt)

      assert query.take == 3
    end

    # The query reads nil on a row with no messages, and on that row it's the key read.
    test "refuses a read of a map keyed by a query over the row's set", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :keyed_by_one in .+ reads nil off a map keyed by a field of the row/,
                   fn -> derived_definition(Module146, :keyed_by_one, ir_plt) end
    end

    test "changes the key a map update names and keeps the others", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module150, :update, ir_plt)

      assert query.take == 13
    end

    test "follows a map update in a helper a builder calls", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module150, :in_helper, ir_plt)

      assert query.take == 3
    end

    test "follows a map update in a function handed to a call the build runs", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module150, :in_closure, ir_plt)

      assert query.take == 3
    end

    test "follows a map update of several pairs, with a key held in a variable", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module150, :several_pairs, ir_plt)

      assert query.take == 23
    end

    test "keeps the last value of equal updated keys when the literal key is last", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module150, :equal_keys_literal_last, ir_plt)

      assert query.take == 3
    end

    test "keeps the last value of equal updated keys when the variable key is last", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} =
        derived_definition(Module150, :equal_keys_variable_last, ir_plt)

      assert query.take == 3
    end

    test "changes the field a struct update names and keeps the rest of the struct", %{
      ir_plt: ir_plt
    } do
      {{:query, query}, _read_modules} = derived_definition(Module150, :struct_update, ir_plt)

      assert query.take == 1
    end

    test "keeps a variable bound in the map a map update changes", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module150, :variable_in_map, ir_plt)

      assert query.take == 4
    end

    test "keeps a variable bound in a value of a map update", %{ir_plt: ir_plt} do
      {{:query, query}, _read_modules} = derived_definition(Module150, :variable_in_value, ir_plt)

      assert query.take == 6
    end

    test "refuses a map update of a key the map doesn't have", %{ir_plt: ir_plt} do
      fixture = "test/elixir/support/fixtures/compiler/query_extractor/module_149.ex"
      update_line = source_line(fixture, "%{wrap_term(opts) | limti: 3}")
      call_line = source_line(fixture, "updated = with_misspelled_limit(opts)")

      expected_msg =
        normalize_newlines("""
        #{fixture}:#{update_line}: derived field :missing_key in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module150 updates key :limti of a value that has no such key - known keys: :limit, :other

            #{@app} #{fixture}:#{update_line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module149.with_misspelled_limit/1
            #{@app} #{fixture}:#{call_line}: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module149.missing_key/2
            #{@app} lib/my_app/member.ex:6: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module150.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module150, :missing_key, ir_plt)
      end
    end

    test "refuses a map update of a key a struct doesn't have", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :struct_missing_key in .+ updates key :limti of a value that has no such key - known keys: :__struct__, :limit, :other/,
                   fn -> derived_definition(Module150, :struct_missing_key, ir_plt) end
    end

    test "names the first missing key of a map update in source order", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :missing_keys in .+ updates key :second of a value that has no such key/,
                   fn -> derived_definition(Module150, :missing_keys, ir_plt) end
    end

    test "refuses a map update of a key equal only loosely to one the map has", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :loose_key in .+ updates key 1\.0 of a value that has no such key - known keys: 1/,
                   fn -> derived_definition(Module150, :loose_key, ir_plt) end
    end

    test "refuses a map update of a value that is no map", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :not_a_map in .+ updates \[1\], which is not a map - the code raises BadMapError there/,
                   fn -> derived_definition(Module150, :not_a_map, ir_plt) end
    end

    test "refuses a map update of a field of the row", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :row_field_map in .+ uses a field of the row in a map update - a field of the row reaches query stages and query builders only/,
                   fn -> derived_definition(Module150, :row_field_map, ir_plt) end
    end

    test "refuses a map update of a key that is a field of the row", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :row_field_key in .+ uses a field of the row in a map update - a field of the row reaches query stages and query builders only/,
                   fn -> derived_definition(Module150, :row_field_key, ir_plt) end
    end

    test "refuses a map update to a value that is a field of the row", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :row_field_value in .+ uses a field of the row in a map update - a field of the row reaches query stages and query builders only/,
                   fn -> derived_definition(Module150, :row_field_value, ir_plt) end
    end

    test "refuses a map update to a value holding a field of the row", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :row_field_nested in .+ uses a field of the row in a map update/,
                   fn -> derived_definition(Module150, :row_field_nested, ir_plt) end
    end

    test "refuses a map update of a map holding a field of the row under another key", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :row_field_held in .+ uses a field of the row in a map update - a field of the row reaches query stages and query builders only/,
                   fn -> derived_definition(Module150, :row_field_held, ir_plt) end
    end

    test "keeps a refusal inside a function when a helper the build runs rescues it", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :refusal_rescued in .+ pattern-matches in its body/,
                   fn -> derived_definition(Module146, :refusal_rescued, ir_plt) end
    end

    test "reports a refusal inside a function over the error a helper raises instead", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :refusal_replaced in .+ pattern-matches in its body/,
                   fn -> derived_definition(Module146, :refusal_replaced, ir_plt) end
    end

    # The first half pins that a raw Erlang error still reaches a helper's catch as it was raised,
    # even when the error names a formatter that returns something unusable.
    test "reports a refusal over a helper's throw, and leaves the errors it catches alone", %{
      ir_plt: ir_plt
    } do
      {{:query, raw_error_query}, _read_modules} =
        derived_definition(Module146, :erlang_error_caught, ir_plt)

      assert raw_error_query.take == 1

      {{:query, formatted_error_query}, _read_modules} =
        derived_definition(Module146, :formatted_error_caught, ir_plt)

      assert formatted_error_query.take == 2

      assert_raise Hologram.CompileError,
                   ~r/derived field :refusal_thrown_over in .+ pattern-matches in its body/,
                   fn -> derived_definition(Module146, :refusal_thrown_over, ir_plt) end
    end

    # The task rescues what the function raises and hands back a fallback the code never produces.
    test "refuses a function run in another process, even when that process rescues", %{
      ir_plt: ir_plt
    } do
      assert_raise Hologram.CompileError,
                   ~r/derived field :refusal_in_task in .+ runs a function in another process/,
                   fn -> derived_definition(Module146, :refusal_in_task, ir_plt) end
    end

    # The task is linked to the walk, so a raise inside it would kill the walk instead of refusing.
    test "refuses a harmless function run in a linked task", %{ir_plt: ir_plt} do
      assert_raise Hologram.CompileError,
                   ~r/derived field :harmless_in_task in .+ runs a function in another process/,
                   fn -> derived_definition(Module146, :harmless_in_task, ir_plt) end
    end

    test "takes the case clause a known value matches", %{ir_plt: ir_plt} do
      {definition, _read_modules} = derived_definition(Module142, :by_case, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 2
                }}
    end

    test "takes the first cond clause whose condition holds for a known value", %{ir_plt: ir_plt} do
      {definition, _read_modules} = derived_definition(Module142, :cond_sized, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 3
                }}
    end

    test "takes the branch of an if on a known value", %{ir_plt: ir_plt} do
      {definition, _read_modules} = derived_definition(Module142, :if_strict, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 1
                }}
    end

    test "takes the clause whose guard holds for a known value", %{ir_plt: ir_plt} do
      {definition, _read_modules} = derived_definition(Module142, :bounded_large, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 10
                }}
    end

    test "takes the clause after one whose guard fails for a known value", %{ir_plt: ir_plt} do
      {definition, _read_modules} = derived_definition(Module142, :bounded_small, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 5
                }}
    end

    test "takes the clause after one whose guard raises for a known value", %{ir_plt: ir_plt} do
      # length/1 raises on an atom, and a guard that raises doesn't hold, as in Elixir.
      {definition, _read_modules} = derived_definition(Module142, :listed, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]}
                }}
    end

    test "takes the clause whose guards joined by and hold for known values", %{ir_plt: ir_plt} do
      {definition, _read_modules} = derived_definition(Module142, :windowed, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 5
                }}
    end

    test "takes the clause whose guard joined by or holds on its right side", %{ir_plt: ir_plt} do
      {definition, _read_modules} = derived_definition(Module142, :either, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 1
                }}
    end

    test "takes the clause after one naming a variable twice for two different values", %{
      ir_plt: ir_plt
    } do
      {definition, _read_modules} = derived_definition(Module142, :same, ir_plt)

      assert definition ==
               {:query,
                %Query{
                  entity: Entity33,
                  sort: [position: :asc, id: :asc],
                  source: {Entity36, [:channel, :messages]},
                  take: 2
                }}
    end

    test "raises on a case no clause of which matches a known value", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:18: derived field :case_unmatched in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 reaches a case on :closed, which no clause matches - the code raises CaseClauseError there

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:18: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.by_case/2
            #{@app} lib/my_app/member.ex:15: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :case_unmatched, ir_plt)
      end
    end

    test "raises on a cond none of whose conditions holds for a known value", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:79: derived field :cond_unmatched in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 reaches a cond none of whose conditions holds - the code raises CondClauseError there

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:79: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.strictly_sized/2
            #{@app} lib/my_app/member.ex:21: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :cond_unmatched, ir_plt)
      end
    end

    test "raises on a known value no clause of a function matches", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:24: derived field :kind_unmatched in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 calls Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.of_kind/2 with %Hologram.Query{entity: Hologram.Test.Fixtures.Entity.Module33, source: {Hologram.Test.Fixtures.Entity.Module36, [:channel, :messages]}}, :closed, which no clause matches - the code raises FunctionClauseError there

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:24: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.by_kind/2
            #{@app} lib/my_app/member.ex:33: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :kind_unmatched, ir_plt)
      end
    end

    test "raises on a call to an undefined function", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:90: derived field :undefined in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 calls undefined function Hologram.Test.Fixtures.Compiler.QueryExtractor.Module55.missing_helper/1

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:90: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.undefined/1
            #{@app} lib/my_app/member.ex:47: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :undefined, ir_plt)
      end
    end

    test "raises on a field read off a known value that is not a map", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:42: derived field :not_a_map in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 reads field :limit off 5, which is not a map

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:42: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.limited/2
            #{@app} lib/my_app/member.ex:41: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :not_a_map, ir_plt)
      end
    end

    test "raises on a field read off a known map that has no such field", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:54: derived field :no_such_field in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 reads field :lmit off a value that has no such field - known fields: :limit

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:54: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.misspelled/2
            #{@app} lib/my_app/member.ex:39: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :no_such_field, ir_plt)
      end
    end

    test "raises on a query builder building an invalid query", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:40: derived field :invalid in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 builds an invalid query - unknown attribute :nonexistent in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:40: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.invalid/1
            #{@app} lib/my_app/member.ex:31: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :invalid, ir_plt)
      end
    end

    test "raises on an anonymous function of arity 4", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:35: derived field :four_ary in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 uses an anonymous function of arity 4 - only arities 1-3 can be resolved at build time yet

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:35: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.four_ary/1
            #{@app} lib/my_app/member.ex:27: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :four_ary, ir_plt)
      end
    end

    test "raises on a call to a function whose head destructures a parameter", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        lib/my_app/member.ex:23: derived field :destructured in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 calls a function whose head destructures a parameter - only plain names, literals, and _ can be resolved at build time yet

            #{@app} lib/my_app/member.ex:23: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :destructured, ir_plt)
      end
    end

    test "raises on a composite case pattern", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:84: derived field :composite in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 uses a composite case pattern - only variables, literals, and _ can be resolved at build time yet

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:84: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.tagged/2
            #{@app} lib/my_app/member.ex:17: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :composite, ir_plt)
      end
    end

    test "raises on a pattern match in a query builder's body", %{ir_plt: ir_plt} do
      expected_msg =
        ~r/^test\/elixir\/support\/fixtures\/compiler\/query_extractor\/module_141\.ex:49: derived field :body_match in Hologram\.Test\.Fixtures\.Compiler\.QueryExtractor\.Module142 pattern-matches in its body - only plain variable binds can be resolved at build time yet\n/

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :body_match, ir_plt)
      end
    end

    test "raises on a query builder outside the project", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        lib/my_app/member.ex:43: derived field :outside in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 calls Function.identity/1, which the build cannot follow - a query builder is a module of the project

            #{@app} lib/my_app/member.ex:43: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :outside, ir_plt)
      end
    end

    test "raises on a path read off a set a stage narrowed", %{ir_plt: ir_plt} do
      expected_msg =
        normalize_newlines("""
        test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:26: derived field :narrowed in Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142 reads channel off a set its stages narrowed - a path goes through relationships, before any stage reads the set

            #{@app} test/elixir/support/fixtures/compiler/query_extractor/module_141.ex:26: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module141.channel_of/1
            #{@app} lib/my_app/member.ex:37: Hologram.Test.Fixtures.Compiler.QueryExtractor.Module142.__derived_definition__/1\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        derived_definition(Module142, :narrowed, ir_plt)
      end
    end
  end
end
