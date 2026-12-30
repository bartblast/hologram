defmodule Hologram.MigrationTest.AliasReferenceTracer do
  @moduledoc false

  # Reports to the compiling process each reference to the traced alias, with the function
  # it is made from - nil for a module-body reference, which is a compile-time dependency.
  @spec trace(tuple | atom, Macro.Env.t()) :: :ok
  def trace({:alias_reference, _meta, Hologram.MigrationTest.Traced = module}, env) do
    send(self(), {:alias_reference, module, env.function})
    :ok
  end

  def trace(_event, _env), do: :ok
end

defmodule Hologram.MigrationTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration

  alias Hologram.Migration.Value
  alias Hologram.MigrationTest.AliasReferenceTracer
  alias Hologram.Reflection

  # Compiles a migration from a file holding the given body, and returns the module with the file's
  # text.
  defp compile_migration_file(body) do
    app_dir = Path.join([Reflection.tmp_dir(), "tests", "migration", random_string()])
    dir = Path.join([app_dir, "app", "migrations"])

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(app_dir) end)

    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    module = Module.concat(random_module(), V20260813091522000)

    source = """
    defmodule #{inspect(module)} do
      use Hologram.Migration

      #{body}

      create_entity_type MyApp.Task
    end
    """

    path = Path.join(dir, "20260813091522000.ex")
    File.write!(path, source)

    [{^module, _bytecode}] = Code.compile_file(path)

    {module, source}
  end

  defp control_flow_msg(lines) do
    "migration ops inside an if, a case, a comprehension or other control flow would run whatever " <>
      "it says - write them at the top level of the migration, or right inside the block of an " <>
      "entity type op like update_entity_type:\n" <>
      Enum.map_join(lines, "\n", &"  app/migrations/20260813091522000.ex:#{&1}")
  end

  defp ops(body) do
    "20260813091522000"
    |> compile_migration(body)
    |> then(& &1.__hologram_migration__().ops)
  end

  defp spliced_unquote_msg(line) do
    "an op can't unquote where the function it's compiled into may splice the code in, like " <>
      "outside a quote, in a body piped into one or in a quote's separate options (line #{line}) " <>
      "- write @x for a value of the file, or put a quote's body in its parentheses"
  end

  test "exports no add_role, which is read only in entity type blocks" do
    macros = Hologram.Migration.__info__(:macros)

    refute Keyword.has_key?(macros, :add_role)
  end

  test "exports none of the old op names" do
    old_names = [
      :create_entity,
      :delete_entity,
      :designate_user_entity,
      :modify_attribute,
      :modify_entity,
      :modify_relationship,
      :modify_role,
      :rename_entity
    ]

    exported_names =
      :macros
      |> Hologram.Migration.__info__()
      |> Keyword.keys()

    assert :create_entity_type in exported_names
    assert Enum.filter(old_names, &(&1 in exported_names)) == []
  end

  describe "__after_compile__/2" do
    test "rejects a module referencing an entity by its pre-rename name" do
      body = """
      rename_entity_type MyApp.Old, MyApp.New

      update_entity_type MyApp.Old do
        add_attribute :title, :string
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:7 references MyApp.Old, renamed on line 4 - " <>
          "use MyApp.New"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "accepts a module updating an entity by its old name before renaming it" do
      body = """
      update_entity_type MyApp.Old do
        add_attribute :title, :string
      end

      rename_entity_type MyApp.Old, MyApp.New
      """

      module = compile_migration("20260813091522000", body)

      assert Enum.map(module.__hologram_migration__().ops, & &1.op) == [
               :add_attribute,
               :rename_entity_type
             ]
    end

    test "refuses an op holding a value the database can't keep" do
      body = """
      create_entity_type MyApp.Task

      update_entity_type MyApp.Task do
        add_attribute :title, :string, default: hd([fn -> "a" end])
      end
      """

      error = catch_error(compile_migration("20260813091522000", body))

      assert %Hologram.CompileError{file: "app/migrations/20260813091522000.ex", line: 7} = error

      assert error.message =~
               "an op holds a value that can't be stored in the database - can't encode #Function"
    end

    test "takes an op holding an improper list" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, default: ["a" | "b"]
      end
      """

      assert [%{opts: [default: ["a" | "b"]]}] = ops(body)
    end

    test "refuses an op holding an improper list whose tail is a bitstring that isn't a binary" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, default: ["a" | <<1::1>>]
      end
      """

      error = catch_error(compile_migration("20260813091522000", body))

      assert %Hologram.CompileError{file: "app/migrations/20260813091522000.ex", line: 5} = error

      assert error.message =~
               "an op holds a value that can't be stored in the database - can't encode <<1::size(1)>>"
    end

    test "refuses an op holding a bitstring that isn't a binary" do
      for line <- [
            "add_attribute :title, :string, default: <<1::1>>",
            "add_attribute :status, :enum, values: [:todo, <<1::1>>]",
            "add_attribute :title, :string, default: %{a: {1, <<1::1>>}}",
            "add_attribute :title, :string, backfill: ^<<1::1>>",
            "delete_attribute :title, old_clients_get: ^<<1::1>>"
          ] do
        body = """
        update_entity_type MyApp.Task do
          #{line}
        end
        """

        error = catch_error(compile_migration("20260813091522000", body))

        assert %Hologram.CompileError{file: "app/migrations/20260813091522000.ex", line: 5} =
                 error

        assert error.message =~
                 "an op holds a value that can't be stored in the database - can't encode <<1::size(1)>>"
      end
    end

    test "refuses a date or a time holding a bitstring that isn't a binary" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :due_at, :datetime, default: due_at()
      end

      defp due_at, do: %{~U[2026-01-01 00:00:00Z] | zone_abbr: <<1::1>>}
      """

      error = catch_error(compile_migration("20260813091522000", body))

      assert %Hologram.CompileError{file: "app/migrations/20260813091522000.ex", line: 5} = error

      assert error.message =~
               "an op holds a value that can't be stored in the database - can't encode <<1::size(1)>>"
    end

    test "takes an op holding a string with a NUL" do
      body = ~S"""
      update_entity_type MyApp.Task do
        add_attribute :title, :string, default: "a\0b"
      end
      """

      assert [%{opts: [default: "a\0b"]}] = ops(body)
    end

    test "refuses an op holding a struct of fields its type doesn't take" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :due_on, :date, default: due_on()
      end

      defp due_on, do: %{__struct__: Date, calendar: Calendar.ISO, year: nil, month: 1, day: 1}
      """

      error = catch_error(compile_migration("20260813091522000", body))

      assert %Hologram.CompileError{file: "app/migrations/20260813091522000.ex", line: 5} = error
      assert error.message =~ "an op holds a value that can't be stored in the database - "
    end

    test "refuses a date or a time of fields its type doesn't take, nested in another value" do
      for default <- [
            "[a: %{__struct__: Date, calendar: Calendar.ISO, year: nil, month: 1, day: 1}]",
            "{1, %{__struct__: DateTime, calendar: Calendar.ISO, year: 2026}}",
            "%{%{__struct__: NaiveDateTime, calendar: Calendar.ISO, year: 2026} => 1}",
            "%{__struct__: Range, first: %{__struct__: Time, calendar: Calendar.ISO, hour: nil}}"
          ] do
        body = """
        update_entity_type MyApp.Task do
          add_attribute :due_on, :date, default: due_on()
        end

        defp due_on, do: #{default}
        """

        assert_raise Hologram.CompileError, ~r/an op holds a value that can't be stored/, fn ->
          compile_migration("20260813091522000", body)
        end
      end
    end

    test "refuses a backfill naming a function of the module the backfill didn't generate" do
      body = """
      def opts do
        value = %Hologram.Migration.Value{
          args: [:status],
          term: {:function, __MODULE__, :module_info, [:status]}
        }

        [backfill: value]
      end

      update_entity_type MyApp.Trip do
        add_attribute :value, :string, opts()
      end
      """

      assert_raise Hologram.CompileError, ~r/wasn't written as a backfill expression/, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "refuses a module body setting the list of generated backfill functions" do
      body = """
      @__hologram_migration_backfill_functions__ [{__MODULE__, :module_info, [:status]}]

      def opts do
        value = %Hologram.Migration.Value{
          args: [:status],
          term: {:function, __MODULE__, :module_info, [:status]}
        }

        [backfill: value]
      end

      update_entity_type MyApp.Trip do
        add_attribute :value, :string, opts()
      end
      """

      assert_raise Hologram.CompileError, ~r/is the attribute Hologram lists the functions/, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "refuses a module body making the list of generated backfill functions accumulate" do
      body = """
      Module.register_attribute(__MODULE__, :__hologram_migration_backfill_functions__,
        accumulate: true
      )

      @__hologram_migration_backfill_functions__ {__MODULE__, :module_info, [:status]}

      def opts do
        value = %Hologram.Migration.Value{
          args: [:status],
          term: {:function, __MODULE__, :module_info, [:status]}
        }

        [backfill: value]
      end

      update_entity_type MyApp.Trip do
        add_attribute :value, :string, opts()
      end
      """

      assert_raise Hologram.CompileError, ~r/is the attribute Hologram lists the functions/, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "fails the build when an op cannot be evaluated" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :count, :integer, default: String.to_integer("x")
      end
      """

      # Elixir 1.19 also warns that the call in the op will fail.
      Code.with_diagnostics(fn ->
        assert_raise ArgumentError, fn ->
          compile_migration("20260813091522000", body)
        end
      end)
    end
  end

  describe "__before_compile__/1" do
    test "refuses an Elixir backfill fn reading an attribute in code that never runs" do
      body = """
      @suffix "!"

      :erlang.orelse(
        true,
        update_entity_type MyApp.Task do
          add_attribute :first, :string, backfill: fn title -> title <> @suffix end
        end
      )
      """

      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert_raise Hologram.CompileError, ~r/reads @suffix/, fn ->
          compile_migration("20260813091522000", body)
        end
      end)
    end

    test "refuses an op that reads an attribute in module-body code that never runs" do
      body = """
      @default "a"

      :erlang.orelse(
        true,
        update_entity_type MyApp.Task do
          add_attribute :first, :string, default: @default
        end
      )
      """

      expected_msg =
        "a migration op reads an attribute in module-body code that never runs, so the op " <>
          "would record nil for it - ops are recorded wherever they are written, so write " <>
          "them outside if, case and the like:\n" <>
          "  app/migrations/20260813091522000.ex:9 - reads @default"

      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration("20260813091522000", body)
        end
      end)
    end

    test "refuses an op reading an attribute in an if as one in control flow" do
      for option <- ["default: @value", "backfill: fn title -> title <> @value end"] do
        body = """
        @value "a"

        if false do
          update_entity_type MyApp.Task do
            add_attribute :first, :string, #{option}
          end
        end
        """

        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert_error Hologram.CompileError, control_flow_msg([7]), fn ->
            compile_migration("20260813091522000", body)
          end
        end)
      end
    end

    control_flows = [
      {"an if that runs",
       """
       if true do
         create_entity_type MyApp.Task
       end
       """, 5},
      {"an if that doesn't run",
       """
       if false do
         create_entity_type MyApp.Task
       end
       """, 5},
      {"an else",
       """
       if true do
         :ok
       else
         create_entity_type MyApp.Task
       end
       """, 7},
      {"an unless",
       """
       unless false do
         create_entity_type MyApp.Task
       end
       """, 5},
      {"a case",
       """
       case 1 do
         _value -> create_entity_type MyApp.Task
       end
       """, 5},
      {"a cond",
       """
       cond do
         true -> create_entity_type MyApp.Task
       end
       """, 5},
      {"a with",
       """
       with _value <- 1 do
         create_entity_type MyApp.Task
       end
       """, 5},
      {"a for",
       """
       for _index <- [1, 2] do
         create_entity_type MyApp.Task
       end
       """, 5},
      {"a try",
       """
       try do
         create_entity_type MyApp.Task
       after
         :ok
       end
       """, 5},
      {"a receive",
       """
       receive do
         :never_sent -> :ok
       after
         0 -> create_entity_type MyApp.Task
       end
       """, 7},
      {"a fn",
       """
       Enum.each([1, 2], fn _index ->
         create_entity_type MyApp.Task
       end)
       """, 5},
      {"the right side of &&",
       """
       true &&
         create_entity_type(MyApp.Task)
       """, 5}
    ]

    for {name, body, line} <- control_flows do
      test "refuses an op in #{name}" do
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert_error Hologram.CompileError, control_flow_msg([unquote(line)]), fn ->
            compile_migration("20260813091522000", unquote(body))
          end
        end)
      end
    end

    test "refuses a flat op on a role in an if" do
      body = """
      if true do
        delete_role MyApp.Admin
      end
      """

      assert_error Hologram.CompileError, control_flow_msg([5]), fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "lists every op in control flow in line order, and none at the top level" do
      body = """
      create_entity_type MyApp.First

      if true do
        create_entity_type MyApp.Second

        update_entity_type MyApp.First do
          add_attribute :title, :string
        end
      end

      create_entity_type MyApp.Third

      for _index <- [1, 2] do
        delete_entity_type MyApp.Fourth
      end
      """

      assert_error Hologram.CompileError, control_flow_msg([7, 9, 17]), fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "lists a line holding two ops in control flow once" do
      body = """
      if true, do: create_entity_type(MyApp.First), else: create_entity_type(MyApp.Second)
      """

      assert_error Hologram.CompileError, control_flow_msg([4]), fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "refuses an op naming a field by a comprehension's variable as one in control flow" do
      body = """
      for field <- [:title, :status] do
        update_entity_type MyApp.Task do
          delete_attribute field
        end
      end
      """

      # Elixir warns that the variable is unused.
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert_error Hologram.CompileError, control_flow_msg([5]), fn ->
          compile_migration("20260813091522000", body)
        end
      end)
    end

    test "refuses a key naming a field by a comprehension's variable as one in control flow, whatever its condition names" do
      body = """
      for field <- [:title] do
        update_entity_type MyApp.Task do
          add_unique [field], when: title != nil
        end
      end
      """

      # Elixir warns that the variable is unused.
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert_error Hologram.CompileError, control_flow_msg([5]), fn ->
          compile_migration("20260813091522000", body)
        end
      end)
    end

    unquotes = [
      {"a field name",
       """
       for value <- [:title, :status] do
         update_entity_type MyApp.Task do
           delete_attribute unquote(value)
         end
       end
       """},
      {"an entity type",
       """
       for value <- [MyApp.Task, MyApp.Project] do
         create_entity_type unquote(value)
       end
       """},
      {"an option's value",
       """
       for value <- ["a", "b"] do
         update_entity_type MyApp.Task do
           add_attribute :title, :string, default: unquote(value)
         end
       end
       """},
      {"a backfill",
       """
       for value <- ["a", "b"] do
         update_entity_type MyApp.Task do
           add_attribute :title, :string, backfill: unquote(value)
         end
       end
       """},
      {"what old clients get of an attribute",
       """
       for value <- ["a", "b"] do
         update_entity_type MyApp.Task do
           delete_attribute :title, old_clients_get: unquote(value)
         end
       end
       """},
      {"what old clients get of an entity type",
       """
       for value <- [[], nil] do
         delete_entity_type MyApp.Task, old_clients_get: unquote(value)
       end
       """},
      {"a part of a key's condition",
       """
       for value <- [:title, :status] do
         update_entity_type MyApp.Task do
           add_unique [:title], when: unquote(value) != nil
         end
       end
       """},
      {"a key's options",
       """
       for value <- [[], []] do
         update_entity_type MyApp.Task do
           add_unique [:title], unquote(value)
         end
       end
       """},
      {"an option create_role doesn't take",
       """
       for value <- ["a", "b"] do
         create_role MyApp.Admin, old_clients_get: unquote(value)
       end
       """},
      {"a role renamed to a name",
       """
       for value <- [MyApp.Admin, MyApp.Owner] do
         rename_role unquote(value), :editor
       end
       """},
      {"an option update_role doesn't take",
       """
       for value <- ["a", "b"] do
         update_role MyApp.Admin, old_clients_get: unquote(value)
       end
       """}
    ]

    for {name, body} <- unquotes do
      test "refuses an op unquoting a comprehension's variable as #{name} as one in control flow" do
        # Elixir warns that the variable is unused.
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          assert_error Hologram.CompileError, control_flow_msg([5]), fn ->
            compile_migration("20260813091522000", unquote(body))
          end
        end)
      end
    end

    test "refuses an unquote at the top level as one the function may splice in" do
      body = """
      update_entity_type MyApp.Task do
        delete_attribute unquote(:title)
      end
      """

      assert_error Hologram.CompileError, spliced_unquote_msg(5), fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "refuses an unquote in a backfill at the top level as no backfill word" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, backfill: unquote("a")
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: unquote/1 is no backfill word - the words are <>, split, at, coalesce, count and most_common, and a value from the surrounding code is pinned with ^"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "refuses a bare field name before an error of a statement after it" do
      body = """
      update_entity_type MyApp.Task do
        delete_attribute status
        add_attribute :title, :string, backfill: foo(1)
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: delete_attribute names a field with an atom, got: status - write :status"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "refuses an unquote written before a bare field name first" do
      bodies = [
        """
        update_entity_type MyApp.Task do

          delete_attribute unquote(:title)
          delete_attribute status
        end
        """,
        """
        update_entity_type MyApp.Task do

          delete_attribute(unquote(:title)); delete_attribute(status)
        end
        """,
        """


        update_entity_type unquote(MyApp.Task) do
          delete_attribute status
        end
        """
      ]

      for body <- bodies do
        assert_error Hologram.CompileError, spliced_unquote_msg(6), fn ->
          compile_migration("20260813091522000", body)
        end
      end
    end

    test "refuses a bare field name written before an unquote first" do
      body = """
      update_entity_type MyApp.Task do
        delete_attribute status
        delete_attribute unquote(:title)
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: delete_attribute names a field with an atom, got: status - write :status"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "refuses a bare field name before the options beside it" do
      body = """
      update_entity_type MyApp.Task do
        delete_attribute status, unknown: 1
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: delete_attribute names a field with an atom, got: status - write :status"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "refuses a field named by a variable set at the top level as a bare name" do
      body = """
      field = :title

      update_entity_type MyApp.Task do
        delete_attribute field
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:7: delete_attribute names a field with an atom, got: field - write :field"

      # Elixir warns that the variable is unused.
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration("20260813091522000", body)
        end
      end)
    end

    test "takes ops at the top level around an if holding no op" do
      body = """
      create_entity_type MyApp.First

      if true do
        :ok
      end

      create_entity_type MyApp.Second
      """

      assert [%{entity_type: MyApp.First}, %{entity_type: MyApp.Second}] = ops(body)
    end

    test "takes an op in parentheses" do
      body = """
      (
        alias MyApp.Task, as: Item

        create_entity_type Item
      )
      """

      assert [%{entity_type: MyApp.Task}] = ops(body)
    end

    test "leaves nothing in the module body the compiler warns about" do
      body = """
      @default "a"

      create_entity_type MyApp.Task do
        add_attribute :title, :string, default: @default
      end

      delete_role MyApp.Admin
      """

      # Captured stderr would hold the warnings of tests running at the same time too.
      {_module, diagnostics} =
        Code.with_diagnostics(fn -> compile_migration("20260813091522000", body) end)

      assert diagnostics == []
    end
  end

  describe "__hologram_migration__/0" do
    test "returns the version, the path and the ops of the module body, in file order" do
      module =
        compile_migration("20260813091522000", """
        create_entity_type MyApp.Task do
          add_attribute :title, :string
        end

        delete_entity_type MyApp.Archive
        """)

      assert module.__hologram_migration__() == %{
               version: "20260813091522000",
               path: "app/migrations/20260813091522000.ex",
               ops: [
                 %{op: :create_entity_type, entity_type: MyApp.Task, line: 4},
                 %{
                   op: :add_attribute,
                   entity_type: MyApp.Task,
                   name: :title,
                   type: :string,
                   opts: [],
                   line: 5
                 },
                 %{op: :delete_entity_type, entity_type: MyApp.Archive, line: 8}
               ],
               source_code: nil
             }
    end

    test "returns the text of the file the module is in" do
      {module, source} = compile_migration_file("# Żółty: the comments are kept too.")

      assert module.__hologram_migration__().source_code == source
    end

    test "returns no text of a file holding a NUL, which the database refuses" do
      {module, source} = compile_migration_file(~s(@moduledoc "a) <> <<0>> <> ~s("))

      assert source =~ <<0>>
      assert module.__hologram_migration__().source_code == nil
    end

    test "returns no ops for a module without any" do
      module = compile_migration("20260813091522000", "")

      assert module.__hologram_migration__().ops == []
    end

    test "keeps a regex option" do
      module =
        compile_migration("20260813091522000", """
        update_entity_type MyApp.Task do
          add_attribute :code, :string, format: ~r/^[A-Z]+$/i
        end
        """)

      assert [%{opts: [format: regex]}] = module.__hologram_migration__().ops
      assert Regex.source(regex) == "^[A-Z]+$"
      assert Regex.opts(regex) == [:caseless]
    end

    test "resolves an alias where the op is written, not where the module ends" do
      module =
        compile_migration("20260813091522000", """
        alias MyApp.Short

        create_entity_type Short

        alias MyApp.Long.Short

        delete_entity_type Short
        """)

      assert [first, second] = module.__hologram_migration__().ops
      assert first.entity_type == MyApp.Short
      assert second.entity_type == MyApp.Long.Short
    end

    test "returns the flat ops of every kind" do
      module =
        compile_migration("20260813091522000", """
        create_role MyApp.Roles.Admin
        update_role MyApp.Roles.Admin, extends: MyApp.Roles.Member
        rename_role MyApp.Roles.Admin, MyApp.Roles.Owner
        delete_role MyApp.Roles.Guest
        set_user_entity_type MyApp.User
        delete_role_grants()
        rename_entity_type MyApp.Old, MyApp.New
        resolve! :entity_types, deleted: [MyApp.Gone], added: [MyApp.Came]
        """)

      assert module.__hologram_migration__().ops == [
               %{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 4},
               %{
                 op: :update_role,
                 role: MyApp.Roles.Admin,
                 changes: [extends: MyApp.Roles.Member],
                 line: 5
               },
               %{op: :rename_role, from: MyApp.Roles.Admin, to: MyApp.Roles.Owner, line: 6},
               %{op: :delete_role, role: MyApp.Roles.Guest, line: 7},
               %{op: :set_user_entity_type, entity_type: MyApp.User, line: 8},
               %{op: :delete_role_grants, line: 9},
               %{op: :rename_entity_type, from: MyApp.Old, to: MyApp.New, line: 10},
               %{
                 op: :resolve!,
                 kind: :entity_types,
                 payload: [deleted: [MyApp.Gone], added: [MyApp.Came]],
                 line: 11
               }
             ]
    end

    test "returns the op removing the user entity type" do
      assert ops("set_user_entity_type nil") == [
               %{op: :set_user_entity_type, entity_type: nil, line: 4}
             ]
    end

    test "returns a resolve! op inside an entity type block" do
      module =
        compile_migration("20260813091522000", """
        update_entity_type MyApp.Task do
          resolve! :fill, attributes: [:title]
        end
        """)

      assert module.__hologram_migration__().ops == [
               %{
                 op: :resolve!,
                 entity_type: MyApp.Task,
                 kind: :fill,
                 payload: [attributes: [:title]],
                 line: 5
               }
             ]
    end

    test "evaluates op arguments that call the module's functions and read its attributes" do
      module =
        compile_migration("20260813091522000", """
        @status_default :draft

        update_entity_type MyApp.Task do
          add_attribute :status, :atom, default: @status_default
          add_attribute :code, :string, default: code_default()
        end

        defp code_default, do: "A1"
        """)

      assert [%{opts: [default: :draft]}, %{opts: [default: "A1"]}] =
               module.__hologram_migration__().ops
    end

    test "reads an attribute where the op is written, not where the module ends" do
      module =
        compile_migration("20260813091522000", """
        @default "a"

        update_entity_type MyApp.Task do
          add_attribute :first, :string, default: @default
        end

        @default "b"

        update_entity_type MyApp.Task do
          add_attribute :second, :string, default: @default
        end
        """)

      assert [%{opts: [default: "a"]}, %{opts: [default: "b"]}] =
               module.__hologram_migration__().ops
    end

    test "warns about an attribute an op reads before it is set" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :first, :string, default: @later
      end

      @later "b"
      """

      output =
        ExUnit.CaptureIO.capture_io(:stderr, fn ->
          module = compile_migration("20260813091522000", body)

          send(self(), {:ops, module.__hologram_migration__().ops})
        end)

      assert output =~ "undefined module attribute @later"
      assert output =~ "app/migrations/20260813091522000.ex:5"
      assert_received {:ops, [%{opts: [default: nil]}]}
    end

    test "reads an attribute written with parentheses where the op is written" do
      body = """
      @default "a"

      update_entity_type MyApp.Task do
        add_attribute :first, :string, default: @default()
      end

      @default "b"
      """

      # The parentheses notation is deprecated, and Elixir warns about it.
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        module = compile_migration("20260813091522000", body)

        send(self(), {:ops, module.__hologram_migration__().ops})
      end)

      assert_received {:ops, [%{opts: [default: "a"]}]}
    end

    test "reads an attribute a quote runs where the op is written" do
      for {backfill, value} <- [
            {"fn title -> inspect(quote(bind_quoted: [x: @o], do: x)) <> title end", ~s("1")},
            {"fn title -> inspect([bind_quoted: [x: @o], do: x] |> quote()) <> title end",
             ~s("1")},
            {"fn title -> coalesce(title, ^inspect(quote(do: unquote(@o)))) end", ~s("1")},
            # A bare atom in the option list sets its option to true, and the first one counts.
            {"fn title -> coalesce(title, ^inspect(quote([:unquote, unquote: false], " <>
               "do: unquote(@o)))) end", ~s("1")},
            # A quote's separate options are code even in a quote of a quote.
            {"fn title -> coalesce(title, ^inspect(quote(do: quote(unquote(@o), do: 1)))) end",
             ~s("1")},
            {"fn title -> coalesce(title, ^inspect([] |> quote(do: unquote(@o)))) end", ~s("1")}
          ] do
        module =
          compile_migration("20260813091522000", """
          @o "1"

          update_entity_type MyApp.Task do
            add_attribute :first, :string, backfill: #{backfill}
          end

          @o "2"

          update_entity_type MyApp.Task do
            add_attribute :second, :string, default: @o
          end
          """)

        assert [%{opts: [backfill: backfill_value]}, %{opts: [default: "2"]}] =
                 module.__hologram_migration__().ops

        result =
          case backfill_value.term do
            {:function, ^module, name, [:title]} -> apply(module, name, [""])
            {:coalesce, [{:name, [:title]}, {:value, result}]} -> result
          end

        assert result =~ value
        refute result =~ ~s("2")
      end
    end

    test "reads an attribute in a quote's option list where the op is written" do
      for quoted <- ["quote([@opts, do: x])", "[@opts, do: x] |> quote()"] do
        module =
          compile_migration("20260813091522000", """
          @opts {:bind_quoted, [x: "early"]}

          update_entity_type MyApp.Task do
            add_attribute :first, :string,
              backfill: fn title -> coalesce(title, ^inspect(#{quoted})) end
          end

          @opts {:bind_quoted, [x: "late"]}

          update_entity_type MyApp.Task do
            add_attribute :second, :string, default: inspect(@opts)
          end
          """)

        assert [%{opts: [backfill: %{term: {:coalesce, [_title, {:value, result}]}}]}, _second] =
                 module.__hologram_migration__().ops

        assert result =~ "early"
        refute result =~ "late"
      end
    end

    test "leaves an attribute in a quote's body as data, piped or not" do
      for quoted <- [
            "quote(do: @o)",
            "[do: @o] |> quote()",
            "quote(do: quote(do: unquote(@o)))",
            "quote(unquote: false, do: unquote(@o))",
            # Left of the pipe are the quote's separate options.
            "[unquote: false] |> quote(do: unquote(@o))",
            "Kernel.|>([bind_quoted: [y: 2]], quote(do: unquote(@o)))",
            # The function splices nothing in code a quote runs, so a quote piped there follows
            # its own options.
            "quote(do: unquote([unquote: false, do: unquote(@o)] |> quote()))",
            "quote(do: unquote([bind_quoted: [y: 1], do: unquote(@o)] |> quote()))",
            "quote(bind_quoted: [x: [unquote: false, do: unquote(@o)] |> quote()], do: x)",
            # A pipe on the right side is the stages after the left side, the first a quote.
            "[do: @o] |> (quote() |> inspect())",
            "Kernel.|>([do: @o], quote() |> inspect())",
            # So is Kernel's pipe given only a stage.
            "[do: @o] |> Kernel.|>(quote())",
            "[unquote: false] |> Kernel.|>(quote(do: unquote(@o)))"
          ] do
        module =
          compile_migration("20260813091522000", """
          update_entity_type MyApp.Task do
            add_attribute :first, :string, backfill: fn title -> coalesce(title, ^inspect(#{quoted})) end
          end
          """)

        assert [%{opts: [backfill: %{term: {:coalesce, [{:name, [:title]}, {:value, result}]}}]}] =
                 module.__hologram_migration__().ops

        assert result =~ "{:o, "
        refute result =~ "__hologram_migration_"
      end
    end

    test "refuses an attribute a quote unquotes under options only the compiler can read" do
      for quoted <- ["quote(@opts, do: unquote(@o))", "@opts |> quote(do: unquote(@o))"] do
        body = """
        @opts []
        @o "1"

        update_entity_type MyApp.Task do
          add_attribute :first, :string,
            backfill: fn title -> coalesce(title, ^inspect(#{quoted})) end
        end
        """

        error =
          assert_raise Hologram.CompileError, fn ->
            compile_migration("20260813091522000", body)
          end

        assert error.message ==
                 "an op can't unquote @o in a quote whose options only the compiler can read, " <>
                   "like an attribute (line 9) - write the options out, or don't unquote the " <>
                   "attribute"
      end
    end

    test "refuses an attribute a quote unquotes under an option an attribute in its list sets" do
      for {opts, quoted} <- [
            {"{:unquote, true}", "quote([@opts, bind_quoted: [x: 1], do: unquote(@o)])"},
            {"{:unquote, false}", "quote([@opts, do: unquote(@o)])"}
          ] do
        body = """
        @opts #{opts}
        @o "1"

        update_entity_type MyApp.Task do
          add_attribute :first, :string,
            backfill: fn title -> coalesce(title, ^inspect(#{quoted})) end
        end
        """

        error =
          assert_raise Hologram.CompileError, fn ->
            compile_migration("20260813091522000", body)
          end

        assert error.message ==
                 "an op can't unquote @o in a quote whose options only the compiler can read, " <>
                   "like an attribute (line 9) - write the options out, or don't unquote the " <>
                   "attribute"
      end
    end

    test "reads an attribute a quote unquotes under an unquote written before an attribute in its list" do
      module =
        compile_migration("20260813091522000", """
        @opts {:unquote, false}
        @o "early"

        update_entity_type MyApp.Task do
          add_attribute :first, :string,
            backfill: fn title ->
              coalesce(title, ^inspect(quote([{:unquote, true}, @opts, {:do, unquote(@o)}])))
            end
        end

        @o "late"

        update_entity_type MyApp.Task do
          add_attribute :second, :string, default: @o
        end
        """)

      assert [%{opts: [backfill: %{term: {:coalesce, [_title, {:value, result}]}}]}, _second] =
               module.__hologram_migration__().ops

      assert result == inspect("early")
    end

    test "refuses an unquote the function an op is compiled into splices in" do
      pins = [
        "unquote(quote(do: @o))",
        "unquote(@ast)",
        "[unquote: false, do: unquote(@o)] |> quote()",
        "[bind_quoted: [y: 1], do: unquote(title)] |> quote()",
        "Kernel.|>([do: unquote(@o)], quote())",
        "[do: String.unquote(@fun)(1)] |> quote()",
        # The function splices in a quote's separate options when it has another unquote, which
        # another op can add.
        "quote([bind_quoted: [x: unquote(@o)]], do: x)",
        "quote([bind_quoted: [x: [do: unquote(@o)] |> quote()]], do: x)",
        "[do: quote([bind_quoted: [x: unquote(@o)]], do: x)] |> quote()",
        "[unquote: false, do: quote(unquote(@o), do: 1)] |> quote()"
      ]

      elixir_bodies = [
        "unquote(@o) <> title",
        "String.unquote(@fun)(title)",
        "title |> String.unquote(@fun)",
        "Kernel.|>(title, String.unquote(@fun))",
        "inspect([do: unquote(title)] |> quote()) <> title"
      ]

      options =
        ["default: unquote(@o)"] ++
          Enum.map(pins, &"backfill: fn title -> coalesce(title, ^inspect(#{&1})) end") ++
          Enum.map(elixir_bodies, &"backfill: fn title -> #{&1} end")

      for {option, form} <- [
            {"default: [unquote_splicing([@o])]", :unquote_splicing},
            {"backfill: fn title -> Enum.join([unquote_splicing([@o]), title]) end",
             :unquote_splicing}
            | Enum.map(options, &{&1, :unquote})
          ] do
        body = """
        @ast quote(do: @o)
        @fun :upcase
        @o "1"

        update_entity_type MyApp.Task do
          add_attribute :first, :string, #{option}
        end
        """

        error =
          assert_raise Hologram.CompileError, fn ->
            compile_migration("20260813091522000", body)
          end

        assert error.message ==
                 "an op can't #{form} where the function it's compiled into may splice the " <>
                   "code in, like outside a quote, in a body piped into one or in a quote's " <>
                   "separate options (line 9) - write @x for a value of the file, or put a " <>
                   "quote's body in its parentheses"
      end
    end

    test "refuses an alias the op's code declares" do
      pin = &"backfill: fn title -> coalesce(title, ^#{&1}) end"
      declared = ~s[alias String, as: Lib; Lib.reverse("abc")]

      for {option, form} <- [
            {pin.("(#{declared})"), :alias},
            {pin.(~s[(alias String; Lib.reverse("abc"))]), :alias},
            {pin.(~s[(alias String.{Chars}; Lib.reverse("abc"))]), :alias},
            {pin.(~s[(require String, as: Lib; Lib.reverse("abc"))]), :require},
            # Options not written out may hold as:.
            {pin.(~s[(require String, @o; Lib.reverse("abc"))]), :require},
            {pin.("inspect(quote(do: unquote((#{declared}))))"), :alias},
            {pin.("inspect(quote(bind_quoted: [x: (#{declared})], do: x))"), :alias},
            # Options only the compiler can read may let the unquote run.
            {pin.("inspect(quote(@opts, do: unquote((#{declared}))))"), :alias},
            {"backfill: fn title -> (alias String, as: Lib; Lib.reverse(title)) end", :alias},
            {"default: (#{declared})", :alias}
          ] do
        body = """
        @o [as: Lib]
        @opts []
        alias Enum, as: Lib
        update_entity_type MyApp.Task do
          add_attribute :first, :string, #{option}
        end
        """

        error =
          assert_raise Hologram.CompileError, fn ->
            compile_migration("20260813091522000", body)
          end

        assert error.message ==
                 "an op can't declare an alias inside its code - put the #{form} at the top of " <>
                   "the module"

        assert error.line == 8
      end
    end

    test "keeps a require that declares no alias, and what only looks like an alias" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :first, :string,
          backfill: fn title -> coalesce(title, ^(require Integer; inspect(Integer.is_even(2)))) end

        add_attribute :second, :string,
          backfill: fn title -> coalesce(title, ^inspect(quote(do: alias(String, as: Lib)))) end

        add_attribute :third, :string, default: (alias = "a"; alias)
        add_attribute :fourth, :string, default: inspect(%{alias: 1}.alias)

        add_attribute :fifth, :string,
          backfill: fn title -> coalesce(title, ^(require Integer, warn: false; "a")) end
      end
      """

      module = compile_migration("20260813091523000", body)

      assert [first, second, third, fourth, fifth] = module.__hologram_migration__().ops

      assert %{name: :first, opts: [backfill: %Value{term: {:coalesce, [_title, value: "true"]}}]} =
               first

      assert %{
               name: :second,
               opts: [backfill: %Value{term: {:coalesce, [_title, value: quoted]}}]
             } =
               second

      assert quoted =~
               ~s({:alias, [context: #{inspect(module)}], [{:__aliases__, [alias: false], [:String]})

      assert %{name: :third, opts: [default: "a"]} = third
      assert %{name: :fourth, opts: [default: "1"]} = fourth

      assert %{name: :fifth, opts: [backfill: %Value{term: {:coalesce, [_title, value: "a"]}}]} =
               fifth
    end

    test "keeps an alias a quote takes from a pipe on a pipe's right side" do
      for default <- [
            "[do: (alias String, as: Lib)] |> (quote() |> Macro.to_string())",
            "Macro.to_string([do: (alias String, as: Lib)] |> Kernel.|>(quote()))"
          ] do
        body = """
        update_entity_type MyApp.Task do
          add_attribute :first, :string, default: #{default}
        end
        """

        module = compile_migration("20260813091522000", body)

        assert [%{op: :add_attribute, opts: opts}] = module.__hologram_migration__().ops
        assert opts[:default] == "alias String, as: Lib"
      end
    end

    test "keeps an alias in a do that a quote with separate options ignores" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :first, :string,
          default: Macro.to_string(quote([], [do: :standard, do: unquote((alias String, as: Lib))]))
      end
      """

      module = compile_migration("20260813091522000", body)

      assert [%{op: :add_attribute, opts: opts}] = module.__hologram_migration__().ops
      assert opts[:default] == ":standard"
    end

    test "refuses a call to the migration's macro in an op" do
      macros = """
      defmacrop same(x), do: quote(do: unquote(x) == @o)
      defmacrop up(x), do: x
      """

      cases = [
        {"default: o()", "", "o/0"},
        {~s|default: "a" \|> up()|, macros, "up/1"},
        {"backfill: fn title -> coalesce(title, ^o()) end", "", "o/0"},
        {~s|default: (case "1" do x when same(x) -> "y"; _x -> "n" end)|, macros, "same/1"},
        # An unquote under options only the compiler can read may run.
        {"default: inspect(quote(@opts, do: unquote(o())))", "", "o/0"},
        # A guard defined where the module body doesn't run vouches for nothing.
        {"default: g(1)", "if false, do: defguardp(g(x) when x == 1)\ndefmacrop g(x), do: x",
         "g/1"},
        # Nor does one beside another clause of its name, or one a macro replaced.
        {"default: g(1)", "defmacrop g(1), do: quote(do: @o)\ndefguardp g(x) when x == 2", "g/1"},
        {"default: g(1)",
         "defguardp g(x) when x == 1\ndefoverridable g: 1\ndefmacrop g(_x), do: quote(do: @o)",
         "g/1"},
        {"default: g(1)",
         "defguardp g(x) when x == 1\nModule.delete_definition(__MODULE__, {:g, 1})\n" <>
           "defmacrop g(_x), do: quote(do: @o)", "g/1"},
        # A head's defaults go only to the clause right after it.
        {"default: g(1)",
         "defguardp g(x, y \\\\ 1)\ndefguardp g(x, y) when x == y\n" <>
           "Module.delete_definition(__MODULE__, {:g, 2})\n" <>
           "Module.delete_definition(__MODULE__, {:g, 1})\n" <>
           "defmacrop g(_x), do: quote(do: @o)\ndefguardp g(x, y) when x == y", "g/1"}
      ]

      for kind <- ["defmacro", "defmacrop"],
          {option, extra, call} <- cases do
        body = """
        @o "1"
        @opts []
        #{kind} o, do: quote(do: @o)

        update_entity_type MyApp.Task do
          add_attribute :first, :string, #{option}
        end

        #{extra}
        @o "2"
        """

        error =
          assert_raise Hologram.CompileError, fn ->
            compile_migration("20260813091522000", body)
          end

        assert error.message ==
                 "a migration op can't call the migration's macro #{call} - make it a defp, or " <>
                   "a defguardp in a guard"

        assert error.line == 8
      end
    end

    test "refuses a guard's shorter arity once a macro replaced its full one" do
      body = """
      @o "1"
      defguardp g(x, y \\\\ "1") when x == y
      defoverridable g: 2
      defmacrop g(_x, _y), do: quote(do: @o)

      update_entity_type MyApp.Task do
        add_attribute :first, :string, default: if(g("1"), do: "y", else: "n")
      end
      """

      error =
        assert_raise Hologram.CompileError, fn -> compile_migration("20260813091522000", body) end

      assert error.message ==
               "a migration op can't call the migration's macro g/1 - make it a defp, or " <>
                 "a defguardp in a guard"
    end

    test "accepts a guard of the migration and a quoted call to its macro in an op" do
      module =
        compile_migration("20260813091522000", """
        @o "1"
        defguardp short(x) when byte_size(x) < 3 and x != @o

        update_entity_type MyApp.Task do
          add_attribute :first, :string, default: (case "ab" do x when short(x) -> "y"; _x -> "n" end)
          add_attribute :second, :string, default: if(short("1"), do: "y", else: "n")
          add_attribute :third, :string, default: inspect(quote(do: o()))
        end

        defmacrop o, do: quote(do: @o)
        @o "2"

        def read_o, do: @o
        """)

      assert [
               %{opts: [default: "y"]},
               %{opts: [default: "n"]},
               %{opts: [default: "{:o, [], []}"]}
             ] =
               module.__hologram_migration__().ops
    end

    test "accepts a guard of the migration called with its defaults in an op" do
      # The defaults can be declared in a head of their own.
      for guard <- [
            "defguardp long(text, limit \\\\ 3) when byte_size(text) > limit",
            "defguardp long(text, limit \\\\ 3)\ndefguardp long(text, limit) when byte_size(text) > limit"
          ] do
        module =
          compile_migration("20260813091522000", """
          #{guard}

          update_entity_type MyApp.Task do
            add_attribute :first, :string, default: if(long("Paris"), do: "y", else: "n")
            add_attribute :second, :string, default: if(long("Paris", 9), do: "y", else: "n")
          end
          """)

        assert [%{opts: [default: "y"]}, %{opts: [default: "n"]}] =
                 module.__hologram_migration__().ops
      end
    end

    test "keeps a field access a quote holds as data in an op" do
      module =
        compile_migration("20260813091522000", """
        update_entity_type MyApp.Task do
          add_attribute :first, :string, default: Macro.to_string(quote(do: x.y))
          add_attribute :second, :string, default: Macro.to_string([do: x.y] |> quote())
          add_attribute :third, :string, default: Macro.to_string(quote(do: unquote(%{y: "z"}.y)))
        end
        """)

      assert [
               %{opts: [default: "x.y"]},
               %{opts: [default: "x.y"]},
               %{opts: [default: ~s("z")]}
             ] = module.__hologram_migration__().ops
    end

    test "refuses a field access in an unquote of a quote whose options only the compiler can read" do
      body = """
      @opts []

      update_entity_type MyApp.Task do
        add_attribute :first, :string,
          default: Macro.to_string(quote(@opts, do: unquote(%{y: "z"}.y)))
      end
      """

      error =
        assert_raise Hologram.CompileError, fn -> compile_migration("20260813091522000", body) end

      assert error.message ==
               "a migration can't read a field in an unquote of a quote whose options only the " <>
                 "compiler can read, like an attribute - write the options out, or read the field " <>
                 "with Map.fetch!/2"

      assert error.line == 8
    end

    # Collected from this compile alone, since stderr takes other tests' output too.
    test "raises no unused alias warning for an alias used only in ops" do
      {_module, diagnostics} =
        Code.with_diagnostics(fn ->
          compile_migration("20260813091522000", """
          alias MyApp.Task

          create_entity_type Task
          """)
        end)

      assert Enum.map(diagnostics, & &1.message) == []
    end

    test "names the entity types of its ops as runtime references, not compile-time ones" do
      previous_tracers = Code.get_compiler_option(:tracers)
      Code.put_compiler_option(:tracers, [AliasReferenceTracer | previous_tracers])

      try do
        compile_migration("20260813091522000", "create_entity_type Hologram.MigrationTest.Traced")
      after
        Code.put_compiler_option(:tracers, previous_tracers)
      end

      assert_received {:alias_reference, Hologram.MigrationTest.Traced,
                       {:__hologram_migration__, 0}}

      refute_received {:alias_reference, Hologram.MigrationTest.Traced, nil}
    end
  end

  describe "__using__/1" do
    test "rejects a migration module outside the app/migrations directory" do
      code = """
      defmodule MyApp.Migrations.V20260813091522000 do
        use Hologram.Migration
      end
      """

      expected_msg =
        "lib/my_app/20260813091522000.ex uses Hologram.Migration - " <>
          "migration files live in the app/migrations/ directory"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "lib/my_app/20260813091522000.ex")
      end
    end

    test "rejects a migration file whose name is not a version" do
      code = """
      defmodule MyApp.Migrations.V20260813091522000 do
        use Hologram.Migration
      end
      """

      expected_msg =
        "invalid migration file name app/migrations/add_tasks.ex - a migration file is named " <>
          "after its version: 17 digits of a UTC time down to the millisecond with the " <>
          ~s(".ex" extension, e.g. "20260813091500945.ex") <>
          ", or is the migration draft, draft.ex"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "app/migrations/add_tasks.ex")
      end
    end

    test "rejects a migration file name with fewer or more than 17 digits" do
      for version <- ["20260813091522", "202608130915220000"] do
        expected_msg =
          "invalid migration file name app/migrations/#{version}.ex - a migration file is " <>
            "named after its version: 17 digits of a UTC time down to the millisecond with " <>
            ~s(the ".ex" extension, e.g. "20260813091500945.ex") <>
            ", or is the migration draft, draft.ex"

        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration(version, "")
        end
      end
    end

    test "rejects a migration file name whose digits aren't a real date and time" do
      # December 40, February 29 of a common year, hour 24 and second 60.
      for version <- [
            "20261240120000000",
            "20260229120000000",
            "20260813240000000",
            "20260813091560000"
          ] do
        expected_msg =
          "invalid migration file name app/migrations/#{version}.ex - #{version} isn't a real " <>
            "date and time, and a migration file is named after the UTC time it was made at"

        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration(version, "")
        end
      end
    end

    test "accepts a migration file named after February 29 of a leap year" do
      module = compile_migration("20280229235959999", "")

      assert module.__hologram_migration__().version == "20280229235959999"
    end

    test "rejects a module whose name does not end in the version of its file" do
      code = """
      defmodule MyApp.Migrations.V20260813091522000 do
        use Hologram.Migration
      end
      """

      expected_msg =
        "app/migrations/20260901120000000.ex defines MyApp.Migrations.V20260813091522000 - " <>
          "the module name must end in V20260901120000000"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "app/migrations/20260901120000000.ex")
      end
    end

    test "rejects an op in a module that does not use Hologram.Migration" do
      code = """
      defmodule MyApp.Migrations.V20260813091522000 do
        use Hologram.Migration

        defmodule Inner do
          create_entity_type MyApp.Lost
        end
      end
      """

      expected_msg =
        "migration ops go in the body of a module that uses Hologram.Migration - " <>
          "app/migrations/20260813091522000.ex:5"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "app/migrations/20260813091522000.ex")
      end
    end

    test "rejects an op inside a function of a migration module" do
      body = """
      def in_function, do: delete_entity_type(MyApp.Archive)
      """

      expected_msg =
        "migration ops go in the body of a module that uses Hologram.Migration - " <>
          "app/migrations/20260813091522000.ex:4"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    for call <- [
          "create_entity_type(MyApp.Task)",
          "create_entity_type(MyApp.Task, do: add_attribute(:title, :string))",
          "create_role(MyApp.Roles.Admin)",
          "delete_entity_type(MyApp.Task)",
          "delete_role(MyApp.Roles.Admin)",
          "delete_role_grants()",
          "set_user_entity_type(MyApp.User)",
          "update_entity_type(MyApp.Task, do: add_attribute(:title, :string))",
          "update_role(MyApp.Roles.Admin, extends: MyApp.Roles.Member)",
          "rename_entity_type(MyApp.Old, MyApp.New)",
          "rename_role(MyApp.Roles.Admin, MyApp.Roles.Owner)",
          "resolve!(:attributes)"
        ] do
      test "rejects #{call} inside a function of a migration module" do
        expected_msg =
          "migration ops go in the body of a module that uses Hologram.Migration - " <>
            "app/migrations/20260813091522000.ex:4"

        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration("20260813091522000", "def in_function, do: #{unquote(call)}")
        end
      end
    end

    test "rejects an op in the wrong place before checking its arguments" do
      body = """
      def in_function, do: create_role(:editor)
      """

      expected_msg =
        "migration ops go in the body of a module that uses Hologram.Migration - " <>
          "app/migrations/20260813091522000.ex:4"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects an op outside a module" do
      code = """
      import Hologram.Migration

      create_entity_type MyApp.Task
      """

      expected_msg =
        "migration ops go in the body of a module that uses Hologram.Migration - " <>
          "app/migrations/20260813091522000.exs:3"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string(code, [], file: "app/migrations/20260813091522000.exs")
      end
    end

    test "rejects a use outside a module" do
      expected_msg =
        "use Hologram.Migration goes in a migration module - " <>
          "app/migrations/20260813091522000.exs:1"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.eval_string("use Hologram.Migration", [],
          file: "app/migrations/20260813091522000.exs"
        )
      end
    end

    test "rejects a migration file in a subdirectory of app/migrations" do
      code = """
      defmodule MyApp.Migrations.V20260813091522000 do
        use Hologram.Migration
      end
      """

      expected_msg =
        "app/migrations/old/20260813091522000.ex uses Hologram.Migration - " <>
          "migration files live in the app/migrations/ directory"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "app/migrations/old/20260813091522000.ex")
      end
    end

    test "rejects a migration file in a migrations directory outside app" do
      code = """
      defmodule MyApp.Migrations.V20260813091522000 do
        use Hologram.Migration
      end
      """

      expected_msg =
        "lib/migrations/20260813091522000.ex uses Hologram.Migration - " <>
          "migration files live in the app/migrations/ directory"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "lib/migrations/20260813091522000.ex")
      end
    end

    test "rejects a migration file with the .exs extension" do
      code = """
      defmodule MyApp.Migrations.V20260813091522000 do
        use Hologram.Migration
      end
      """

      expected_msg =
        "invalid migration file name app/migrations/20260813091522000.exs - a migration file " <>
          "is named after its version: 17 digits of a UTC time down to the millisecond with " <>
          ~s(the ".ex" extension, e.g. "20260813091500945.ex") <>
          ", or is the migration draft, draft.ex"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "app/migrations/20260813091522000.exs")
      end
    end

    test "rejects a module named by a bare atom" do
      code = """
      defmodule :scratch_migration do
        use Hologram.Migration
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex defines :scratch_migration - " <>
          "the module name must end in V20260813091522000"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "app/migrations/20260813091522000.ex")
      end
    end

    test "accepts the migration draft, draft.ex, with a module ending in Draft" do
      module = compile_migration("draft", "create_entity_type MyApp.Task")

      assert %{
               version: :draft,
               path: "app/migrations/draft.ex",
               ops: [%{op: :create_entity_type}]
             } =
               module.__hologram_migration__()
    end

    test "rejects a migration draft whose module doesn't end in Draft" do
      code = """
      defmodule MyApp.Migrations.V20260813091522000 do
        use Hologram.Migration
      end
      """

      expected_msg =
        "app/migrations/draft.ex defines MyApp.Migrations.V20260813091522000 - " <>
          "the module name must end in Draft"

      assert_error Hologram.CompileError, expected_msg, fn ->
        Code.compile_string(code, "app/migrations/draft.ex")
      end
    end

    test "rejects a migration file named like the draft in another way" do
      for file_name <- ["Draft.ex", "draft.exs", "draft_tasks.ex"] do
        code = """
        defmodule MyApp.Migrations.Draft do
          use Hologram.Migration
        end
        """

        expected_msg =
          "invalid migration file name app/migrations/#{file_name} - a migration file is " <>
            "named after its version: 17 digits of a UTC time down to the millisecond with " <>
            ~s(the ".ex" extension, e.g. "20260813091500945.ex") <>
            ", or is the migration draft, draft.ex"

        assert_error Hologram.CompileError, expected_msg, fn ->
          Code.compile_string(code, "app/migrations/#{file_name}")
        end
      end
    end
  end

  describe "locals_without_parens/0" do
    test "is exported by the framework formatter config" do
      {config, _binding} = Code.eval_file(".formatter.exs")
      exported = get_in(config, [:export, :locals_without_parens])

      assert locals_without_parens() -- exported == []
    end
  end

  describe "create_entity_type/1" do
    test "records the op with the entity type and the call line" do
      [result] = ops("create_entity_type MyApp.Task")

      assert result == %{op: :create_entity_type, entity_type: MyApp.Task, line: 4}
    end
  end

  describe "create_entity_type/2" do
    test "records the creation op followed by the member ops" do
      result =
        ops("""
        create_entity_type MyApp.Comment do
          add_attribute(:body, :string)
        end
        """)

      assert [create_op, add_op] = result
      assert create_op == %{op: :create_entity_type, entity_type: MyApp.Comment, line: 4}

      assert add_op == %{
               op: :add_attribute,
               entity_type: MyApp.Comment,
               name: :body,
               type: :string,
               opts: [],
               line: 5
             }
    end

    test "records only the creation op for an empty block" do
      result =
        ops("""
        create_entity_type MyApp.Marker do
        end
        """)

      assert [create_op] = result
      assert create_op == %{op: :create_entity_type, entity_type: MyApp.Marker, line: 4}
    end

    test "rejects a bare name where a member op takes a field name" do
      body = """
      create_entity_type MyApp.Task do
        add_attribute title, :string
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: add_attribute names a field with an atom, got: title - write :title"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end
  end

  describe "create_role/2" do
    test "records the op with the role module, an empty opts list by default, and the call line" do
      [result] = ops("create_role MyApp.Roles.Admin")

      assert result == %{op: :create_role, role: MyApp.Roles.Admin, opts: [], line: 4}
    end

    test "records the op with the role module, the given opts, and the call line" do
      [result] = ops("create_role MyApp.Roles.Owner, extends: MyApp.Roles.Admin")

      assert result == %{
               op: :create_role,
               role: MyApp.Roles.Owner,
               opts: [extends: MyApp.Roles.Admin],
               line: 4
             }
    end

    test "rejects an atom arg naming a role of an entity type" do
      body = """
      create_role :moderator
      """

      expected_msg =
        "create_role :moderator names a role of an entity type - it is added with " <>
          "add_role in a create_entity_type or update_entity_type block (line 4)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end
  end

  describe "delete_entity_type/1" do
    test "records the op with the entity type and the call line" do
      [result] = ops("delete_entity_type MyApp.Task")

      assert result == %{op: :delete_entity_type, entity_type: MyApp.Task, line: 4}
    end
  end

  describe "delete_entity_type/2" do
    test "records the op with what old clients get" do
      [result] = ops("delete_entity_type MyApp.Task, old_clients_get: []")

      assert result == %{
               op: :delete_entity_type,
               entity_type: MyApp.Task,
               opts: [old_clients_get: []],
               line: 4
             }
    end

    test "rejects another option" do
      expected_msg =
        "app/migrations/20260813091522000.ex:4: delete_entity_type takes one option, old_clients_get:"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", "delete_entity_type MyApp.Task, backfill: []")
      end
    end
  end

  describe "delete_role/1" do
    test "records the op with the role module and the call line" do
      [result] = ops("delete_role MyApp.Roles.Admin")

      assert result == %{op: :delete_role, role: MyApp.Roles.Admin, line: 4}
    end

    test "rejects an atom arg naming a role of an entity type" do
      body = """
      delete_role :moderator
      """

      expected_msg =
        "delete_role :moderator is an op on a role of an entity type - " <>
          "it lives inside an update_entity_type or create_entity_type block (line 4)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end
  end

  describe "update_entity_type/2, backfill" do
    test "an add_attribute op carries a computed backfill as data" do
      assert [op] =
               ops("""
               update_entity_type MyApp.Task do
                 add_attribute :city, :string, backfill: destination |> split(", ") |> at(0)
               end
               """)

      assert op.opts == [
               backfill: %Value{
                 term: {:at, {:split, {:name, [:destination]}, {:value, ", "}}, {:value, 0}}
               }
             ]
    end

    test "an add_relationship op carries a computed backfill as data" do
      assert [op] =
               ops("""
               update_entity_type MyApp.Task do
                 add_relationship :owner, MyApp.User, backfill: creator_id
               end
               """)

      assert op.opts == [backfill: %Value{term: {:name, [:creator_id]}}]
    end

    test "an update_attribute op carries a computed backfill as data" do
      assert [op] =
               ops("""
               update_entity_type MyApp.Task do
                 update_attribute :notes, optional: false, backfill: coalesce(description, "")
               end
               """)

      assert op.changes == [
               optional: false,
               backfill: %Value{
                 term: {:coalesce, [{:name, [:description]}, {:value, ""}]}
               }
             ]
    end

    test "an update_relationship op carries a computed backfill as data" do
      assert [op] =
               ops("""
               update_entity_type MyApp.Task do
                 update_relationship :owner, optional: false, backfill: trip.owner_id
               end
               """)

      assert op.changes == [
               optional: false,
               backfill: %Value{term: {:name, [:trip, :owner_id]}}
             ]
    end

    test "a pinned attribute inside an expression reads its value at the op's line" do
      assert [first, second] =
               ops("""
               @fallback "first"

               update_entity_type MyApp.Task do
                 add_attribute :a, :string, backfill: coalesce(title, ^@fallback)
               end

               @fallback "second"

               update_entity_type MyApp.Task do
                 add_attribute :b, :string, backfill: coalesce(title, ^@fallback)
               end
               """)

      assert first.opts[:backfill].term == {:coalesce, [{:name, [:title]}, {:value, "first"}]}
      assert second.opts[:backfill].term == {:coalesce, [{:name, [:title]}, {:value, "second"}]}
    end

    test "a pinned call to the migration's own function reads its result" do
      assert [op] =
               ops("""
               update_entity_type MyApp.Task do
                 add_attribute :tier, :string, backfill: ^default_tier()
               end

               def default_tier, do: "standard"
               """)

      assert op.opts == [backfill: "standard"]
    end

    test "options from a call pass through unlowered" do
      assert [op] =
               ops("""
               update_entity_type MyApp.Task do
                 add_attribute :tier, :string, tier_opts()
               end

               def tier_opts, do: [backfill: "standard"]
               """)

      assert op.opts == [backfill: "standard"]
    end

    test "refuses at the line of the op" do
      error =
        assert_raise Hologram.CompileError, fn ->
          ops("""
          update_entity_type MyApp.Task do
            add_attribute :a, :string

            add_attribute :b, :string, backfill: at(split(title, ""), 0)
          end
          """)
        end

      assert error.line == 7
    end
  end

  describe "update_entity_type/2, old_clients_get" do
    for {label, code, expected} <- [
          {"a constant", ~s("none"), "none"},
          {"nil", "nil", nil},
          {"an empty list", "[]", []},
          {"a pinned value", "^String.upcase(\"none\")", "NONE"},
          {"an expression", ~s(area <> ": " <> name),
           %Value{term: {:concat, [{:name, [:area]}, {:value, ": "}, {:name, [:name]}]}}},
          {"an entity", "creator", %Value{term: {:name, [:creator]}}},
          {"a path ending in an entity", "trip.owner", %Value{term: {:name, [:trip, :owner]}}},
          {"a fn with a query body", "fn address -> address.city end",
           %Value{args: [:address], term: {:name, [:address, :city]}}}
        ] do
      test "each op carries #{label}" do
        code = unquote(code)
        expected = unquote(Macro.escape(expected))

        assert ops("""
               update_entity_type MyApp.Task do
                 add_enum_value :status, :in_review, after: :todo, old_clients_get: #{code}
                 delete_attribute :title, old_clients_get: #{code}
                 delete_relationship :owner, old_clients_get: #{code}
                 update_attribute :notes, optional: true, old_clients_get: #{code}
                 update_relationship :creator, optional: true, old_clients_get: #{code}
               end
               """) == [
                 %{
                   op: :add_enum_value,
                   entity_type: MyApp.Task,
                   attribute: :status,
                   value: :in_review,
                   opts: [after: :todo, old_clients_get: expected],
                   line: 5
                 },
                 %{
                   op: :delete_attribute,
                   entity_type: MyApp.Task,
                   name: :title,
                   opts: [old_clients_get: expected],
                   line: 6
                 },
                 %{
                   op: :delete_relationship,
                   entity_type: MyApp.Task,
                   name: :owner,
                   opts: [old_clients_get: expected],
                   line: 7
                 },
                 %{
                   op: :update_attribute,
                   entity_type: MyApp.Task,
                   name: :notes,
                   changes: [optional: true, old_clients_get: expected],
                   line: 8
                 },
                 %{
                   op: :update_relationship,
                   entity_type: MyApp.Task,
                   name: :creator,
                   changes: [optional: true, old_clients_get: expected],
                   line: 9
                 }
               ]
      end
    end

    test "each op carries a fn with an Elixir body as a function of the migration" do
      module =
        compile_migration("20260813091522000", """
        update_entity_type MyApp.Task do
          add_attribute :slug, :string, backfill: fn title -> String.downcase(title) end
          add_enum_value :status, :in_review, old_clients_get: fn title -> pick(title) end
          delete_attribute :notes, old_clients_get: fn title -> String.upcase(title) end
          delete_relationship :owner, old_clients_get: fn title -> String.trim(title) end
          update_attribute :a, optional: true, old_clients_get: fn title -> String.reverse(title) end
          update_relationship :b, optional: true, old_clients_get: fn title -> title <> "!" end
        end

        defp pick("a"), do: :todo
        defp pick(_title), do: :done
        """)

      assert [backfilled | ops] = module.__hologram_migration__().ops

      assert backfilled.opts == [
               backfill: %Value{
                 args: [:title],
                 term: {:function, module, :__backfill_0__, [:title]}
               }
             ]

      results =
        for op <- ops do
          assert {:ok, %Value{args: [:title], term: {:function, ^module, name, [:title]}}} =
                   Value.fetch_old_clients_get(op)

          {name, apply(module, name, ["a "])}
        end

      assert results == [
               {:__old_clients_get_1__, :done},
               {:__old_clients_get_2__, "A "},
               {:__old_clients_get_3__, "a"},
               {:__old_clients_get_4__, " a"},
               {:__old_clients_get_5__, "a !"}
             ]
    end

    test "a bare delete carries no options" do
      assert ops("""
             update_entity_type MyApp.Task do
               delete_attribute :title
               delete_relationship :owner
             end
             """) == [
               %{op: :delete_attribute, entity_type: MyApp.Task, name: :title, line: 5},
               %{op: :delete_relationship, entity_type: MyApp.Task, name: :owner, line: 6}
             ]
    end

    test "an update op carries it beside a backfill" do
      assert [op] =
               ops("""
               update_entity_type MyApp.Task do
                 update_attribute :notes, optional: false, backfill: title, old_clients_get: name
               end
               """)

      assert op.changes == [
               optional: false,
               backfill: %Value{term: {:name, [:title]}},
               old_clients_get: %Value{term: {:name, [:name]}}
             ]
    end

    test "a delete takes options from a call" do
      assert [op] =
               ops("""
               update_entity_type MyApp.Task do
                 delete_attribute :title, opts()
               end

               defp opts, do: [old_clients_get: "none"]
               """)

      assert op.opts == [old_clients_get: "none"]
    end

    for {label, opts} <- [
          {"another option", "optional: true"},
          {"another option beside it", ~s(old_clients_get: "a", optional: true)},
          {"it twice", ~s(old_clients_get: "a", old_clients_get: "b")},
          {"an empty list", "[]"}
        ],
        op <- [:delete_attribute, :delete_relationship] do
      test "rejects a #{op} with #{label}" do
        body = """
        update_entity_type MyApp.Task do
          #{unquote(op)} :title, #{unquote(opts)}
        end
        """

        expected_msg =
          "app/migrations/20260813091522000.ex:5: #{unquote(op)} takes one option, old_clients_get:"

        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration("20260813091522000", body)
        end
      end
    end

    test "rejects a delete with another option from a call" do
      body = """
      update_entity_type MyApp.Task do
        delete_attribute :title, opts()
      end

      defp opts, do: [optional: true]
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: delete_attribute takes one option, old_clients_get:"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    for {op, code} <- [
          add_attribute: "add_attribute :a, :string, optional: true, old_clients_get: name",
          add_relationship: "add_relationship :a, MyApp.User, old_clients_get: name",
          add_role: "add_role :a, old_clients_get: name",
          update_role: "update_role :a, old_clients_get: name"
        ] do
      test "rejects it on #{op}" do
        body = """
        update_entity_type MyApp.Task do
          #{unquote(code)}
        end
        """

        expected_msg =
          "app/migrations/20260813091522000.ex:5: #{unquote(op)} takes no old_clients_get: - it goes on " <>
            "delete_attribute, delete_relationship, delete_entity_type, update_attribute, " <>
            "update_relationship and add_enum_value"

        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration("20260813091522000", body)
        end
      end
    end

    for op <- [:create_role, :update_role] do
      test "rejects it on a global #{op}" do
        body = "#{unquote(op)} MyApp.Roles.Admin, old_clients_get: name"

        error =
          assert_raise Hologram.CompileError, fn ->
            compile_migration("20260813091522000", body)
          end

        assert error.line == 4
        assert error.message =~ "#{unquote(op)} takes no old_clients_get: - "
      end
    end

    test "rejects it on another op, from a call" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, opts()
      end

      defp opts, do: [optional: true, old_clients_get: "none"]
      """

      error =
        assert_raise Hologram.CompileError, fn -> compile_migration("20260813091522000", body) end

      assert error.line == 5
      assert error.message =~ "add_attribute takes no old_clients_get: - "
    end

    test "rejects it on a member of a create_entity_type" do
      body = """
      create_entity_type MyApp.Task do
        add_attribute :title, :string, old_clients_get: "none"
      end
      """

      error =
        assert_raise Hologram.CompileError, fn -> compile_migration("20260813091522000", body) end

      assert error.line == 5
      assert error.message =~ "add_attribute takes no old_clients_get: - "
    end

    test "rejects it on an op of a type the file creates" do
      body = """
      create_entity_type MyApp.Task do
        add_attribute :status, :enum, values: [:todo]
      end

      update_entity_type MyApp.Task do
        add_enum_value :status, :done, old_clients_get: :todo
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:9: add_enum_value says what old clients get of " <>
          "the MyApp.Task this file creates, which no old client has - remove old_clients_get:"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a function of the module named as its fn's" do
      body = """
      def __old_clients_get_0__(title), do: title

      update_entity_type MyApp.Task do
        delete_attribute :notes, old_clients_get: fn title -> String.upcase(title) end
      end
      """

      error =
        assert_raise Hologram.CompileError, fn -> compile_migration("20260813091522000", body) end

      assert error.message =~
               "__old_clients_get_0__/1 is the name an old_clients_get fn runs under - rename " <>
                 "the function"
    end
  end

  describe "update_entity_type/2" do
    test "records the member ops with the entity type injected" do
      result =
        ops("""
        update_entity_type MyApp.Task do
          add_attribute(:priority, :integer, backfill: 0)
          update_attribute(:estimate, type: :float)
          delete_attribute(:legacy)
          rename_attribute(:name, :title)
          resolve!(:attributes, deleted: [:name])
        end
        """)

      assert [add_op, update_op, delete_op, rename_op, resolve_op] = result

      assert add_op == %{
               op: :add_attribute,
               entity_type: MyApp.Task,
               name: :priority,
               type: :integer,
               opts: [backfill: 0],
               line: 5
             }

      assert update_op == %{
               op: :update_attribute,
               entity_type: MyApp.Task,
               name: :estimate,
               changes: [type: :float],
               line: 6
             }

      assert delete_op == %{
               op: :delete_attribute,
               entity_type: MyApp.Task,
               name: :legacy,
               line: 7
             }

      assert rename_op == %{
               op: :rename_attribute,
               entity_type: MyApp.Task,
               from: :name,
               to: :title,
               line: 8
             }

      assert resolve_op == %{
               op: :resolve!,
               entity_type: MyApp.Task,
               kind: :attributes,
               payload: [deleted: [:name]],
               line: 9
             }
    end

    test "records enum value member ops with the entity type injected" do
      result =
        ops("""
        update_entity_type MyApp.Task do
          add_enum_value(:status, :archived, after: :done)
          delete_enum_value(:status, :draft)
          rename_enum_value(:status, :done, :completed)
          reorder_enum_values(:status, [:todo, :doing, :completed])
        end
        """)

      assert [add_op, delete_op, rename_op, reorder_op] = result

      assert add_op == %{
               op: :add_enum_value,
               entity_type: MyApp.Task,
               attribute: :status,
               value: :archived,
               opts: [after: :done],
               line: 5
             }

      assert delete_op == %{
               op: :delete_enum_value,
               entity_type: MyApp.Task,
               attribute: :status,
               value: :draft,
               line: 6
             }

      assert rename_op == %{
               op: :rename_enum_value,
               entity_type: MyApp.Task,
               attribute: :status,
               from: :done,
               to: :completed,
               line: 7
             }

      assert reorder_op == %{
               op: :reorder_enum_values,
               entity_type: MyApp.Task,
               attribute: :status,
               values: [:todo, :doing, :completed],
               line: 8
             }
    end

    test "records relationship member ops with the entity type injected" do
      result =
        ops("""
        update_entity_type MyApp.Task do
          add_relationship(:author, MyApp.User)
          add_relationship(:tags, [MyApp.Tag], optional: true)
          update_relationship(:author, optional: true)
          delete_relationship(:legacy_project)
          rename_relationship(:author, :creator)
        end
        """)

      assert [add_one_op, add_many_op, update_op, delete_op, rename_op] = result

      assert add_one_op == %{
               op: :add_relationship,
               entity_type: MyApp.Task,
               name: :author,
               type: MyApp.User,
               opts: [],
               line: 5
             }

      assert add_many_op == %{
               op: :add_relationship,
               entity_type: MyApp.Task,
               name: :tags,
               type: [MyApp.Tag],
               opts: [optional: true],
               line: 6
             }

      assert update_op == %{
               op: :update_relationship,
               entity_type: MyApp.Task,
               name: :author,
               changes: [optional: true],
               line: 7
             }

      assert delete_op == %{
               op: :delete_relationship,
               entity_type: MyApp.Task,
               name: :legacy_project,
               line: 8
             }

      assert rename_op == %{
               op: :rename_relationship,
               entity_type: MyApp.Task,
               from: :author,
               to: :creator,
               line: 9
             }
    end

    test "records role member ops with the entity type injected" do
      result =
        ops("""
        update_entity_type MyApp.Task do
          add_role(:editor)
          add_role(:owner, extends: :editor)
          update_role(:owner, granted_to: :creator)
          delete_role(:viewer)
          rename_role(:moderator, :maintainer)
        end
        """)

      assert [add_op, add_extends_op, update_op, delete_op, rename_op] = result

      assert add_op == %{
               op: :add_role,
               entity_type: MyApp.Task,
               name: :editor,
               opts: [],
               line: 5
             }

      assert add_extends_op == %{
               op: :add_role,
               entity_type: MyApp.Task,
               name: :owner,
               opts: [extends: :editor],
               line: 6
             }

      assert update_op == %{
               op: :update_role,
               entity_type: MyApp.Task,
               name: :owner,
               changes: [granted_to: :creator],
               line: 7
             }

      assert delete_op == %{
               op: :delete_role,
               entity_type: MyApp.Task,
               name: :viewer,
               line: 8
             }

      assert rename_op == %{
               op: :rename_role,
               entity_type: MyApp.Task,
               from: :moderator,
               to: :maintainer,
               line: 9
             }
    end

    test "records key member ops with the entity type injected" do
      result =
        ops("""
        update_entity_type MyApp.Task do
          add_unique([:workspace, :slug])
          delete_unique([:kind, :slug])
        end
        """)

      assert result == [
               %{
                 op: :add_unique,
                 entity_type: MyApp.Task,
                 fields: [:workspace, :slug],
                 opts: [],
                 line: 5
               },
               %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug], line: 6}
             ]
    end

    test "records a key's condition with the checks lowered" do
      result =
        ops("""
        update_entity_type MyApp.Task do
          add_unique [:workspace, :team, :number], when: team != nil and number != nil
        end
        """)

      assert result == [
               %{
                 op: :add_unique,
                 entity_type: MyApp.Task,
                 fields: [:workspace, :team, :number],
                 opts: [when: [team: {:!=, nil}, number: {:!=, nil}]],
                 line: 5
               }
             ]
    end

    test "records a one-op list for a single-statement block" do
      result =
        ops("""
        update_entity_type MyApp.Task do
          add_attribute(:body, :string)
        end
        """)

      assert [add_op] = result

      assert add_op == %{
               op: :add_attribute,
               entity_type: MyApp.Task,
               name: :body,
               type: :string,
               opts: [],
               line: 5
             }
    end

    test "rejects an unknown op naming it with its line" do
      body = """
      update_entity_type MyApp.Task do
        add_column :title, :string
      end
      """

      expected_msg =
        "unknown migration op add_column/2 at line 5 - see Hologram.Migration for the vocabulary"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    control_flows = [
      {"an if",
       """
       if true do
         delete_attribute :title
       end
       """, 6},
      {"a for",
       """
       for field <- [:title, :status] do
         delete_attribute field
       end
       """, 6},
      {"a case",
       """
       case 1 do
         _value -> delete_attribute :title
       end
       """, 6},
      {"a fn",
       """
       Enum.each([:title, :status], fn field ->
         delete_attribute field
       end)
       """, 6},
      {"the right side of &&",
       """
       true &&
         delete_attribute(:title)
       """, 6},
      {"a capture",
       """
       Enum.each([:title, :status], &delete_attribute/1)
       """, 5},
      {"an if in parentheses",
       """
       (
         :ok
         if true, do: delete_attribute(:title)
       )
       :ok
       """, 7}
    ]

    for {name, code, line} <- control_flows do
      test "rejects an op in #{name} inside the block" do
        body = """
        update_entity_type MyApp.Task do
        #{unquote(code)}
        end
        """

        assert_error Hologram.CompileError, control_flow_msg([unquote(line)]), fn ->
          compile_migration("20260813091522000", body)
        end
      end
    end

    test "lists every op in control flow inside the block in line order" do
      body = """
      update_entity_type MyApp.Task do
        add_attribute :body, :string

        if true do
          delete_attribute :title
          delete_role MyApp.Admin
        else
          update_entity_type MyApp.Project do
            delete_attribute :name
          end

          delete_role_grants()
        end
      end
      """

      assert_error Hologram.CompileError, control_flow_msg([8, 9, 11, 15]), fn ->
        compile_migration("20260813091522000", body)
      end
    end

    misplaced_ops = [
      {"in parentheses",
       """
       (
         delete_attribute :title
         delete_attribute :status
       )
       :ok
       """, "__block__/2", 5},
      {"in a pipe", ":title |> delete_attribute()", "|>/2", 5},
      {"on the right of =", "result = delete_attribute(:title)", "=/2", 5},
      {"on the left of &&", "delete_attribute(:title) && true", "&&/2", 5},
      {"in the block of a mistyped op",
       """
       update_entity MyApp.Project do
         delete_attribute :name
       end
       """, "update_entity/2", 5}
    ]

    for {name, code, call, line} <- misplaced_ops do
      test "rejects an op #{name} inside the block as an unknown op" do
        body = """
        update_entity_type MyApp.Task do
        #{unquote(code)}
        end
        """

        expected_msg =
          "unknown migration op #{unquote(call)} at line #{unquote(line)} - see Hologram.Migration for the vocabulary"

        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration("20260813091522000", body)
        end
      end
    end

    test "rejects an if holding no op as an unknown op" do
      body = """
      update_entity_type MyApp.Task do
        if true do
          :ok
        end
      end
      """

      expected_msg =
        "unknown migration op if/2 at line 5 - see Hologram.Migration for the vocabulary"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a top-level op holding a member op as an unknown op" do
      body = """
      update_entity_type MyApp.Task do
        update_entity_type MyApp.Project do
          delete_attribute :name
        end
      end
      """

      expected_msg =
        "unknown migration op update_entity_type/2 at line 5 - see Hologram.Migration for the vocabulary"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a bare name naming an attribute op" do
      body = """
      update_entity_type MyApp.Task do
        delete_attribute status
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: delete_attribute names a field with an atom, got: status - write :status"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a bare name naming the new name of a rename" do
      body = """
      update_entity_type MyApp.Task do
        rename_attribute :name, title
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: rename_attribute names a field with an atom, got: title - write :title"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "locates a bare name refusal at the bare name" do
      body = """
      update_entity_type MyApp.Task do
        rename_attribute :name,
                         title
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:6: rename_attribute names a field with an atom, got: title - write :title"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a bare name naming a relationship op" do
      body = """
      update_entity_type MyApp.Task do
        add_relationship author, MyApp.User
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: add_relationship names a field with an atom, got: author - write :author"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a bare name naming the attribute of an enum value op" do
      body = """
      update_entity_type MyApp.Task do
        reorder_enum_values status, [:todo, :done]
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: reorder_enum_values names a field with an atom, got: status - write :status"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a bare name naming a field of a unique key" do
      body = """
      update_entity_type MyApp.Task do
        add_unique [workspace, slug]
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: add_unique names a field with an atom, got: workspace - write :workspace"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a bare name naming a field of a unique key with a condition" do
      body = """
      update_entity_type MyApp.Task do
        add_unique [:workspace, number], when: number != nil
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: add_unique names a field with an atom, got: number - write :number"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a key option other than when:" do
      body = """
      update_entity_type MyApp.Task do
        add_unique [:workspace, :number], when: number != nil, name: :by_number
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: add_unique takes one option, when:, like add_unique [:workspace, :number], when: number != nil, got: name: :by_number"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects old_clients_get: on a key as a key option" do
      body = """
      update_entity_type MyApp.Task do
        add_unique [:workspace, :number], when: number != nil, old_clients_get: fn _row -> nil end
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: add_unique takes one option, when:, like add_unique [:workspace, :number], when: number != nil, got: old_clients_get: fn _row -> nil end"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects options on delete_unique" do
      body = """
      update_entity_type MyApp.Task do
        delete_unique [:workspace, :number], when: number != nil
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: delete_unique takes no options - it names a key by its fields alone, and the key's condition goes with it, like delete_unique [:workspace, :number], got: [when: number != nil]"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects old_clients_get: on delete_unique as an option" do
      body = """
      update_entity_type MyApp.Task do
        delete_unique [:workspace, :number], old_clients_get: fn _row -> nil end
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: delete_unique takes no options - it names a key by its fields alone, and the key's condition goes with it, like delete_unique [:workspace, :number], got: [old_clients_get: fn _row -> nil end]"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects old_clients_get: written in place of a key's fields" do
      body = """
      update_entity_type MyApp.Task do
        add_unique old_clients_get: fn _row -> nil end
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:5: add_unique takes no old_clients_get: - it goes on delete_attribute, delete_relationship, delete_entity_type, update_attribute, update_relationship and add_enum_value"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a key's condition naming a field outside the key" do
      body = """
      update_entity_type MyApp.Task do
        add_unique [:workspace, :number],
          when: slug != nil
      end
      """

      expected_msg =
        "app/migrations/20260813091522000.ex:6: a key's condition names slug, which is not a field of the key [:workspace, :number] - it takes only != nil checks on the key's own fields"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects a statement that is not an op call" do
      body = """
      update_entity_type MyApp.Task do
        42
      end
      """

      expected_msg =
        "invalid statement in a migration entity type block starting at line 4 - " <>
          "entity type blocks contain only member ops"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    for {op, code} <- [
          create_role: "create_role MyApp.Roles.Admin, extends: MyApp.Roles.Member",
          delete_role: "delete_role MyApp.Roles.Admin",
          rename_role: "rename_role MyApp.Roles.Admin, MyApp.Roles.Owner",
          update_role: "update_role MyApp.Roles.Admin, extends: MyApp.Roles.Member"
        ] do
      test "rejects #{op} with a module arg inside the block" do
        body = """
        update_entity_type MyApp.Task do
          #{unquote(code)}
        end
        """

        expected_msg =
          "#{unquote(op)} with a role module is a flat top-level statement - " <>
            "move it out of the entity type block (line 5)"

        assert_error Hologram.CompileError, expected_msg, fn ->
          compile_migration("20260813091522000", body)
        end
      end
    end

    test "rejects add_role with a module arg inside the block" do
      body = """
      update_entity_type MyApp.Task do
        add_role MyApp.Roles.Admin
      end
      """

      expected_msg =
        "add_role with a role module is not an op - a global role is created with " <>
          "create_role, outside the entity type block (line 5)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end

    test "rejects create_role with an atom arg inside the block" do
      body = """
      update_entity_type MyApp.Task do
        create_role :moderator, extends: :editor
      end
      """

      expected_msg =
        "create_role :moderator names a role of an entity type - it is added with " <>
          "add_role in a create_entity_type or update_entity_type block (line 5)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end
  end

  describe "update_role/2" do
    test "records the op with the role module, the changes, and the call line" do
      [result] = ops("update_role MyApp.Roles.Owner, extends: MyApp.Roles.Admin")

      assert result == %{
               op: :update_role,
               role: MyApp.Roles.Owner,
               changes: [extends: MyApp.Roles.Admin],
               line: 4
             }
    end

    test "rejects an atom arg naming a role of an entity type" do
      body = """
      update_role :owner, granted_to: :creator
      """

      expected_msg =
        "update_role :owner is an op on a role of an entity type - " <>
          "it lives inside an update_entity_type or create_entity_type block (line 4)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end
  end

  describe "rename_entity_type/2" do
    test "records the op with both entity type names and the call line" do
      [result] = ops("rename_entity_type MyApp.Draft, MyApp.Sketch")

      assert result == %{
               op: :rename_entity_type,
               from: MyApp.Draft,
               to: MyApp.Sketch,
               line: 4
             }
    end
  end

  describe "rename_role/2" do
    test "records the op with both role modules and the call line" do
      [result] = ops("rename_role MyApp.Roles.Admin, MyApp.Roles.Owner")

      assert result == %{
               op: :rename_role,
               from: MyApp.Roles.Admin,
               to: MyApp.Roles.Owner,
               line: 4
             }
    end

    test "rejects an atom arg naming a role of an entity type" do
      body = """
      rename_role :moderator, :maintainer
      """

      expected_msg =
        "rename_role :moderator is an op on a role of an entity type - " <>
          "it lives inside an update_entity_type or create_entity_type block (line 4)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        compile_migration("20260813091522000", body)
      end
    end
  end

  describe "resolve!/2" do
    test "records the op with the kind, an empty payload by default, and the call line" do
      [result] = ops("resolve! :attributes")

      assert result == %{op: :resolve!, kind: :attributes, payload: [], line: 4}
    end

    test "records the op with the kind, the given payload, and the call line" do
      [result] = ops("resolve! :attributes, deleted: [:name], added: [:title]")

      assert result == %{
               op: :resolve!,
               kind: :attributes,
               payload: [deleted: [:name], added: [:title]],
               line: 4
             }
    end
  end
end
