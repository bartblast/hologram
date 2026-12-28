defmodule Hologram.QueryTest do
  use Hologram.Test.BasicCase, async: true

  import ExUnit.CaptureIO, only: [with_io: 2]
  import Hologram.Query

  alias Hologram.Query
  alias Hologram.Query.Stage
  alias Hologram.Reflection
  alias Hologram.Runtime.Cookie
  alias Hologram.Runtime.Deserializer
  alias Hologram.Sync.Request
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module24
  alias Hologram.Test.Fixtures.Entity.Module26
  alias Hologram.Test.Fixtures.Entity.Module28
  alias Hologram.Test.Fixtures.Entity.Module3
  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module33
  alias Hologram.Test.Fixtures.Entity.Module5

  # Modules the tests compile while they run.
  @compile {:no_warn_undefined,
            [Hologram.QueryTest.RelatedStillCompiling, Hologram.QueryTest.StillCompiling]}

  # Compiles the given files at the same time, in a folder of the test's own, and returns the messages of
  # the compile errors. The given modules, which the files define, are unloaded when the test ends, also
  # after a failed compile, which can leave some of them loaded.
  defp compile_files(files, modules, compile_fun \\ &compile_in_memory/2) do
    test_dir =
      modules
      |> hd()
      |> Module.split()
      |> List.last()
      |> Macro.underscore()

    tmp_dir = Path.join([Reflection.tmp_dir(), "tests", "query", test_dir])
    clean_dir(tmp_dir)

    on_exit(fn ->
      Enum.each(modules, &:code.delete/1)
      Enum.each(modules, &:code.purge/1)
    end)

    paths =
      for {code, index} <- Enum.with_index(files) do
        path = Path.join(tmp_dir, "file_#{index}.ex")
        File.write!(path, code)

        path
      end

    {result, _stderr} = with_io(:stderr, fn -> compile_fun.(paths, tmp_dir) end)

    case result do
      {:ok, _modules, _warnings} -> []
      {:error, errors, _warnings} -> Enum.map(errors, & &1.message)
    end
  end

  defp compile_in_memory(paths, _tmp_dir) do
    Kernel.ParallelCompiler.compile(paths, return_diagnostics: true)
  end

  # Leaves the compiled modules unloaded until something waits for them, like a Mix build.
  defp compile_to_folder(paths, tmp_dir) do
    Kernel.ParallelCompiler.compile_to_path(paths, tmp_dir, return_diagnostics: true)
  end

  # A name the update rule word new() shares: outside a rule a call of it is this module's own.
  defp new(value), do: value * 2

  describe "filter/2" do
    test "appends to a query held in a variable" do
      query = filter(Module2, a: true)

      assert filter(query, b > 1).filter == [{:a, :==, true}, {:b, :>, 1}]
    end

    test "composes in a pipe" do
      query =
        Module2
        |> filter(a: true)
        |> filter(b > 1)

      assert query.filter == [{:a, :==, true}, {:b, :>, 1}]
    end

    test "lowers a comparison" do
      assert filter(Module2, b >= 3) == %Query{entity: Module2, filter: [{:b, :>=, 3}]}
    end

    test "lowers a comparison with an attribute" do
      assert filter(Module24, ends_on < starts_on).filter == [
               {:ends_on, :<, {:attribute, :starts_on}}
             ]
    end

    test "lowers a conjunction" do
      assert filter(Module2, a == true and b < 10).filter == [{:a, :==, true}, {:b, :<, 10}]
    end

    test "lowers a membership in a pinned list" do
      values = [1, 2]

      assert filter(Module2, b in ^values).filter == [{:b, :in, [1, 2]}]
    end

    test "lowers a negated membership" do
      assert filter(Module2, c not in ["x"]).filter == [{:c, :not_in, ["x"]}]
    end

    test "reads a pinned call of new as the calling code's own function" do
      assert filter(Module2, b == ^new(2)).filter == [{:b, :==, 4}]
    end

    test "lowers a pinned operand" do
      min = 3

      assert filter(Module2, b >= ^min).filter == [{:b, :>=, 3}]
    end

    test "lowers a quantifier" do
      assert filter(Module26, any(message <- messages, message.body == "hi")) == %Query{
               entity: Module26,
               filter: [{:any, {[:messages], [{:body, :==, "hi"}]}}]
             }
    end

    test "lowers a quantifier comparing the related row with the queried one" do
      query = filter(Module28, any(message <- channel.messages, message.position > position))

      assert query.filter == [
               {:any,
                {[:channel, :messages], [{:position, :>, {:attribute, {:outer, 1, :position}}}]}}
             ]
    end

    test "lowers a range membership into bound triples" do
      assert filter(Module2, b in 3..5).filter == [{:b, :>=, 3}, {:b, :<=, 5}]
    end

    test "lowers a search" do
      query = "ab"

      assert filter(Module2, starts_with(c, ^query)).filter == [{:c, :starts_with, "ab"}]

      assert filter(Module2, contains(c, "ab", mode: :exact)).filter == [
               {:c, :contains_exact, "ab"}
             ]
    end

    test "lowers an equality with nil" do
      assert filter(Module2, b == nil).filter == [{:b, :==, nil}]
    end

    test "lowers keyword equality with a pin" do
      search = "x"

      assert filter(Module2, a: true, c: ^search).filter == [{:a, :==, true}, {:c, :==, "x"}]
    end

    test "takes a pinned predicates list" do
      predicates = [b: {:>=, 3}, c: ["x", "y"]]

      assert filter(Module2, ^predicates).filter == [{:b, :>=, 3}, {:c, :in, ["x", "y"]}]
    end

    test "raises the lowering's compile error" do
      code = """
      import Hologram.Query
      filter(Hologram.Test.Fixtures.Entity.Module2, c: search)
      """

      assert_error Hologram.CompileError,
                   "nofile:2: search reads as an attribute of the queried entity, and a keyword predicate value is a literal or a pinned expression - a value from the surrounding code is pinned: ^search, and a comparison with an attribute is written as an expression: c == search",
                   fn -> Code.eval_string(code) end
    end

    test "raises on a pinned actor" do
      actor = wrap_term({:actor})

      expected_msg =
        "a pinned value can't be a tuple, got: {:actor} - to compare with another attribute, write its name without the pin"

      assert_error Hologram.MisuseError, expected_msg, fn -> filter(Module3, c_id == ^actor) end
    end

    test "raises on a pinned tuple that was encoded and decoded" do
      wire = %{"t" => "t", "d" => ["aattribute", "aa"]}

      {:ok, request} =
        Request.encode(1, [], [["subscribe", "k", "m", "f", [4, %{"t" => "l", "d" => [wire]}]]])

      [subscribe] = Request.decode(request)
      last_index = tuple_size(subscribe) - 1

      [query_arg] =
        subscribe
        |> elem(last_index)
        |> Request.decode_args()

      cookie =
        {:attribute, :a}
        |> Cookie.encode()
        |> Cookie.decode()

      param = Deserializer.deserialize(4, wire)

      expected_msg =
        "a pinned value can't be a tuple, got: {:attribute, :a} - to compare with another attribute, write its name without the pin"

      for value <- [cookie, param, query_arg] do
        assert_error Hologram.MisuseError, expected_msg, fn -> filter(Module2, c == ^value) end
      end
    end

    test "raises on a tuple pinned as a range bound" do
      reference = wrap_term({:attribute, :a})

      assert catch_error(filter(Module2, b in ^reference..5))
      assert catch_error(filter(Module2, b in 1..^reference))
    end

    test "raises on a pinned attribute reference" do
      reference = wrap_term({:attribute, :a})

      expected_msg =
        "a pinned value can't be a tuple, got: {:attribute, :a} - to compare with another attribute, write its name without the pin"

      assert_error Hologram.MisuseError, expected_msg, fn -> filter(Module2, c == ^reference) end
      assert_error Hologram.MisuseError, expected_msg, fn -> filter(Module2, c: ^reference) end
    end

    test "names the pin a variable's name forgot when the query is built" do
      search = "x"

      expected_msg =
        "unknown attribute :search in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned: ^search"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(Module2, c == search and c != ^search)
      end
    end

    test "names the pin a variable's name forgot inside a quantifier when the query is built" do
      since = 3

      expected_msg =
        "unknown attribute :since in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned: ^since"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(
          Module32,
          any(message <- messages, message.position > since and message.position != ^since)
        )
      end
    end

    test "names the left side's forgotten pin beside an attribute a variable is named like" do
      limit = 1
      b = 2

      expected_msg =
        "unknown attribute :limit in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned, on the right side: b > ^limit"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(Module2, limit < b and b != ^limit and b != ^b)
      end
    end

    test "names the right side's forgotten pin when both sides are variables' names" do
      since = 1
      until = 2

      expected_msg =
        "unknown attribute :until in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned: ^until"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(Module2, since < until and b != ^since and b != ^until)
      end
    end

    test "names how to read a field only the bound row declares when the query is built" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module33 declares position, read as message.position"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(Module32, any(message <- messages, position > 1))
      end
    end

    test "names how to read a field only the queried row declares when the query is built" do
      expected_msg =
        "unknown attribute :name in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at - Hologram.Test.Fixtures.Entity.Module32 declares name, read as name"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(Module32, any(message <- messages, message.name == "general"))
      end
    end

    # Inside the quantifier a bare name reads the row it binds under that name.
    test "names no bare spelling for a field only the queried row declares where a quantifier binds its name" do
      expected_msg =
        "unknown attribute :name in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(Module32, any(name <- messages, name.name == "general"))
      end
    end

    test "names how to read a membership's field only the bound row declares when the query is built" do
      expected_msg =
        "unknown attribute :position in Hologram.Test.Fixtures.Entity.Module32 - known attributes: :created_at, :id, :message_count, :name, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - Hologram.Test.Fixtures.Entity.Module33 declares position, read as message.position"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(Module32, any(message <- messages, position in [1, 2]))
      end
    end

    test "names how to read a search's field only the queried row declares when the query is built" do
      expected_msg =
        "unknown attribute :name in Hologram.Test.Fixtures.Entity.Module33 - known attributes: :body, :channel_id, :channel_name, :created_at, :id, :later_count, :position, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :tier, :updated_at - Hologram.Test.Fixtures.Entity.Module32 declares name, read as name"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        filter(Module32, any(message <- messages, contains(message.name, "gen")))
      end
    end

    test "compares a derived value" do
      assert filter(Module32, message_count > 3).filter == [{:message_count, :>, 3}]
    end

    test "quantifies over a derived set" do
      query = filter(Module32, any(message <- recent_messages, message.body == "hi"))

      assert query.filter == [{:any, {[:recent_messages], [{:body, :==, "hi"}]}}]
    end
  end

  describe "include/2" do
    test "lowers a bare name" do
      assert include(Module3, a).include == %{a: %Query{entity: Module2}}
    end

    test "names the pin a variable's name forgot when the query is built" do
      relationship = :a

      expected_msg =
        "unknown relationship :relationship in Hologram.Test.Fixtures.Entity.Module3 - known relationships and derived fields: :a, :b, :c - a value from the surrounding code is pinned: ^relationship"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        include(Module3, [relationship, ^relationship])
      end
    end

    test "lowers a list of paths" do
      query = include(Module5, [a.a, a.b])

      assert query.include == %{
               a: %Query{
                 entity: Module3,
                 include: %{a: %Query{entity: Module2}, b: %Query{entity: Module2}}
               }
             }
    end

    test "lowers a path" do
      query = include(Module5, a.a)

      assert query.include == %{
               a: %Query{entity: Module3, include: %{a: %Query{entity: Module2}}}
             }
    end

    test "merges two calls through one relationship" do
      query =
        Module5
        |> include(a.a)
        |> include(a.b)

      assert query.include == %{
               a: %Query{
                 entity: Module3,
                 include: %{a: %Query{entity: Module2}, b: %Query{entity: Module2}}
               }
             }
    end

    test "takes a pinned name" do
      relationship = :a

      assert include(Module3, ^relationship).include == %{a: %Query{entity: Module2}}
    end

    test "raises the lowering's compile error" do
      code = """
      import Hologram.Query
      include(Hologram.Test.Fixtures.Entity.Module3, :a)
      """

      assert_error Hologram.CompileError,
                   "nofile:2: include names a relationship with a bare name, got: :a - write a",
                   fn -> Code.eval_string(code) end
    end

    test "raises on a keyword entry pairing a relationship with a function" do
      code = """
      import Hologram.Query
      include(Hologram.Test.Fixtures.Entity.Module3, a: &open/1)
      """

      assert_error Hologram.CompileError,
                   "nofile:2: include takes names and paths, got: [a: &open/1] - a narrowed, ordered or bounded set is a derived field: derived :open_tasks, [Task], fn tasks -> filter(tasks, ...) end",
                   fn -> Code.eval_string(code) end
    end

    test "raises on a keyword entry pairing a relationship with a function in a list" do
      code = """
      import Hologram.Query
      include(Hologram.Test.Fixtures.Entity.Module3, [c, a: fn query -> query end])
      """

      assert_error Hologram.CompileError,
                   "nofile:2: include takes names and paths, got: [a: fn query -> query end] - a narrowed, ordered or bounded set is a derived field: derived :open_tasks, [Task], fn tasks -> filter(tasks, ...) end",
                   fn -> Code.eval_string(code) end
    end

    test "lowers a derived value" do
      assert include(Module32, message_count).include == %{message_count: nil}
    end

    test "lowers a path through a derived set" do
      query = include(Module32, recent_messages.channel)

      assert query.include == %{
               recent_messages: %Query{
                 entity: Module33,
                 include: %{channel: %Query{entity: Module32}}
               }
             }
    end
  end

  describe "inspect/2" do
    test "leaves out every field at its default" do
      assert inspect(%Query{entity: Module2}) ==
               "%Hologram.Query{entity: Hologram.Test.Fixtures.Entity.Module2}"
    end

    test "prints the literal that rebuilds the term" do
      term =
        Module3
        |> filter(c_id: "02wLIRxqmq3AUo6vl2OW37")
        |> narrowed_include(:a, &filter(&1, a: true))
        |> take(5)
        |> one()

      printed = inspect(term)

      {rebuilt, []} = Code.eval_string(printed)

      assert rebuilt == term
    end

    test "shows a counting cardinality before the entity" do
      assert inspect(count(Module2)) ==
               "%Hologram.Query{cardinality: :count, entity: Hologram.Test.Fixtures.Entity.Module2}"
    end

    test "shows an include as its nested struct" do
      term = narrowed_include(Module3, :a, &filter(&1, a: true))

      assert inspect(term) ==
               "%Hologram.Query{entity: Hologram.Test.Fixtures.Entity.Module3, include: %{a: %Hologram.Query{entity: Hologram.Test.Fixtures.Entity.Module2, filter: [{:a, :==, true}]}}}"
    end

    test "shows the filter as its triples" do
      assert inspect(filter(Module2, a == true and b > 1)) ==
               "%Hologram.Query{entity: Hologram.Test.Fixtures.Entity.Module2, filter: [{:a, :==, true}, {:b, :>, 1}]}"
    end

    test "shows the ordering and the view bounds" do
      term =
        Module2
        |> sort(c)
        |> paginate(page: 3, size: 20)

      assert inspect(term) ==
               "%Hologram.Query{entity: Hologram.Test.Fixtures.Entity.Module2, skip: 40, sort: [c: :asc], take: 20}"
    end

    test "shows a derived field's query with its source" do
      term = Stage.sourced(Module26, [:messages])

      assert inspect(term) ==
               "%Hologram.Query{entity: Hologram.Test.Fixtures.Entity.Module28, source: {Hologram.Test.Fixtures.Entity.Module26, [:messages]}}"
    end

    test "shows the trust mark" do
      assert inspect(trust(Module2)) ==
               "%Hologram.Query{entity: Hologram.Test.Fixtures.Entity.Module2, trust: true}"
    end
  end

  describe "module attributes" do
    test "wait for the entity type a query starts from" do
      entity_type = Hologram.QueryTest.StillCompiling.Entity
      module = Hologram.QueryTest.StillCompiling

      files = [
        """
        defmodule #{inspect(module)} do
          import Hologram.Query

          @recent take(#{inspect(entity_type)}, 5)

          def recent, do: @recent
        end
        """,
        """
        Process.sleep(500)

        defmodule #{inspect(entity_type)} do
          use Hologram.Entity
        end
        """
      ]

      assert compile_files(files, [module, entity_type]) == []
      assert module.recent() == %Query{entity: entity_type, take: 5}
    end

    test "load an entity type that is compiled but not loaded" do
      entity_type = Hologram.QueryTest.NotLoaded.Entity
      module = Hologram.QueryTest.NotLoaded

      # One file, so the entity type is always compiled before the query is built.
      file = """
      defmodule #{inspect(entity_type)} do
        use Hologram.Entity
      end

      defmodule #{inspect(module)} do
        import Hologram.Query

        @recent take(#{inspect(entity_type)}, 5)

        def recent, do: @recent
      end
      """

      assert compile_files([file], [module, entity_type], &compile_to_folder/2) == []
    end

    test "wait for the related type an include names" do
      child = Hologram.QueryTest.RelatedStillCompiling.Child
      module = Hologram.QueryTest.RelatedStillCompiling
      parent = Hologram.QueryTest.RelatedStillCompiling.Parent

      files = [
        """
        defmodule #{inspect(module)} do
          import Hologram.Query

          # Leaves the related type as the only one still compiling.
          Code.ensure_compiled!(#{inspect(parent)})

          @with_child include(#{inspect(parent)}, child)

          def with_child, do: @with_child
        end
        """,
        """
        defmodule #{inspect(parent)} do
          use Hologram.Entity

          relationship :child, #{inspect(child)}
        end
        """,
        """
        Process.sleep(500)

        defmodule #{inspect(child)} do
          use Hologram.Entity
        end
        """
      ]

      assert compile_files(files, [module, parent, child]) == []

      assert module.with_child() == %Query{
               entity: parent,
               include: %{child: %Query{entity: child}}
             }
    end

    test "of two entity types querying each other stop the build with a deadlock error" do
      entity_type_1 = Hologram.QueryTest.Deadlocked1
      entity_type_2 = Hologram.QueryTest.Deadlocked2

      files =
        for {entity_type, queried} <- [
              {entity_type_1, entity_type_2},
              {entity_type_2, entity_type_1}
            ] do
          """
          defmodule #{inspect(entity_type)} do
            use Hologram.Entity

            import Hologram.Query

            @recent take(#{inspect(queried)}, 5)

            def recent, do: @recent
          end
          """
        end

      messages = compile_files(files, [entity_type_1, entity_type_2])

      assert Enum.any?(messages, &(&1 =~ "deadlock"))
      refute Enum.any?(messages, &(&1 =~ "is not an entity type module"))
    end

    test "can't query the module they stand in" do
      entity_type = Hologram.QueryTest.OwnModule

      file = """
      defmodule #{inspect(entity_type)} do
        use Hologram.Entity

        import Hologram.Query

        @recent take(__MODULE__, 5)

        def recent, do: @recent
      end
      """

      assert [message] = compile_files([file], [entity_type])

      assert message =~
               "Hologram.QueryTest.OwnModule is still compiling, so a query in its own module attribute can't start from it - move the query into a function"
    end

    test "refuse a module still compiling that isn't an entity type" do
      module = Hologram.QueryTest.NotEntityType
      queried = Hologram.QueryTest.NotEntityType.Queried

      files = [
        """
        defmodule #{inspect(module)} do
          import Hologram.Query

          @recent take(#{inspect(queried)}, 5)

          def recent, do: @recent
        end
        """,
        """
        Process.sleep(500)

        defmodule #{inspect(queried)} do
        end
        """
      ]

      assert [message] = compile_files(files, [module, queried])

      assert message =~
               ~s(Hologram.QueryTest.NotEntityType.Queried is not an entity type module or a query term - a query starts from a module with the "use Hologram.Entity" directive)
    end
  end

  describe "paginate/2" do
    test "lowers a pinned option" do
      page = 3

      query = paginate(Module2, page: ^page, size: 20)

      assert {query.skip, query.take} == {40, 20}
    end

    test "takes pinned options" do
      opts = [page: 1, size: 10]

      query = paginate(Module2, ^opts)

      assert {query.skip, query.take} == {0, 10}
    end

    test "raises the lowering's compile error" do
      code = """
      import Hologram.Query
      paginate(Hologram.Test.Fixtures.Entity.Module2, page: page, size: 20)
      """

      assert_error Hologram.CompileError,
                   "nofile:2: a paginate option takes an integer or a pinned expression, got: page - a value from the surrounding code is pinned: ^page",
                   fn -> Code.eval_string(code) end
    end
  end

  describe "skip/2" do
    test "lowers a literal" do
      assert skip(Module2, 40).skip == 40
    end

    test "lowers a pinned bound" do
      start = 40

      assert skip(Module2, ^start).skip == 40
    end

    test "raises the lowering's compile error" do
      code = """
      import Hologram.Query
      skip(Hologram.Test.Fixtures.Entity.Module2, start)
      """

      assert_error Hologram.CompileError,
                   "nofile:2: skip takes an integer or a pinned expression, got: start - a value from the surrounding code is pinned: ^start",
                   fn -> Code.eval_string(code) end
    end
  end

  describe "sort/2" do
    test "lowers a bare name" do
      assert sort(Module2, c).sort == [c: :asc]
    end

    test "lowers a keyword list with a pinned direction" do
      direction = :desc

      assert sort(Module2, c: ^direction).sort == [c: :desc]
    end

    test "lowers a list of bare names" do
      assert sort(Module2, [a, c]).sort == [a: :asc, c: :asc]
    end

    test "names the pin a variable's name forgot when the query is built" do
      sort_field = :c

      expected_msg =
        "unknown attribute :sort_field in Hologram.Test.Fixtures.Entity.Module2 - known attributes: :a, :b, :c, :created_at, :id, :server_created_at, :server_created_seq, :server_updated_at, :server_updated_seq, :updated_at - a value from the surrounding code is pinned: ^sort_field"

      assert_error Hologram.MisuseError, expected_msg, fn ->
        sort(Module2, [sort_field, {^sort_field, :desc}])
      end
    end

    test "takes a pinned spec" do
      spec = [c: :desc]

      assert sort(Module2, ^spec).sort == [c: :desc]
    end

    test "raises the lowering's compile error" do
      code = """
      import Hologram.Query
      sort(Hologram.Test.Fixtures.Entity.Module2, :c)
      """

      assert_error Hologram.CompileError,
                   "nofile:2: sort names an attribute with a bare name, got: :c - write c",
                   fn -> Code.eval_string(code) end
    end

    test "lowers a derived value" do
      assert sort(Module32, message_count: :desc).sort == [{:message_count, :desc}]
    end
  end

  describe "take/2" do
    test "lowers a literal" do
      assert take(Module2, 5).take == 5
    end

    test "lowers a pinned bound" do
      page_size = 20

      assert take(Module2, ^page_size).take == 20
    end

    test "raises the lowering's compile error" do
      code = """
      import Hologram.Query
      take(Hologram.Test.Fixtures.Entity.Module2, page_size)
      """

      assert_error Hologram.CompileError,
                   "nofile:2: take takes an integer or a pinned expression, got: page_size - a value from the surrounding code is pinned: ^page_size",
                   fn -> Code.eval_string(code) end
    end
  end

  describe "marking the module a stage is called in" do
    test "marks it once, however many stages it calls" do
      attributes = __MODULE__.__info__(:attributes)

      assert Keyword.get_values(attributes, Reflection.query_stages_attribute()) == [[true]]
    end

    test "a stage called outside a module builds its query" do
      code = """
      import Hologram.Query
      take(Hologram.Test.Fixtures.Entity.Module2, 1)
      """

      assert {%Query{take: 1}, _bindings} = Code.eval_string(code)
    end

    test "a stage expanded into a module no longer open builds its query" do
      assert {%Query{take: 1}, _bindings} = Code.eval_string("take(Module2, 1)", [], __ENV__)
    end
  end
end
