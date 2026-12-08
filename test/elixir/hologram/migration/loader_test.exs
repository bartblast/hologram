defmodule Hologram.Migration.LoaderTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Migration.Loader

  alias Hologram.Reflection

  defp write_migrations_dir_file!(app_dir, file_name) do
    dir = Path.join([app_dir, "app", "migrations"])

    File.mkdir_p!(dir)

    dir
    |> Path.join(file_name)
    |> File.write!("")
  end

  describe "from_modules!/1" do
    test "returns the migrations of the given modules ordered by version" do
      later = compile_migration("20260813142237000", "delete_entity_type MyApp.Archive")
      earlier = compile_migration("20260813091522000", "create_entity_type MyApp.Task")

      assert from_modules!([later, earlier]) == [
               %{
                 version: "20260813091522000",
                 path: "app/migrations/20260813091522000.ex",
                 ops: [%{op: :create_entity_type, entity_type: MyApp.Task, line: 4}],
                 source_code: nil,
                 module: earlier
               },
               %{
                 version: "20260813142237000",
                 path: "app/migrations/20260813142237000.ex",
                 ops: [%{op: :delete_entity_type, entity_type: MyApp.Archive, line: 4}],
                 source_code: nil,
                 module: later
               }
             ]
    end

    test "returns an empty list for no modules" do
      assert from_modules!([]) == []
    end

    test "rejects two modules defining the same version" do
      first = compile_migration("20260813091522000", "create_entity_type MyApp.Task")
      second = compile_migration("20260813091522000", "delete_entity_type MyApp.Archive")

      expected_msg =
        "migration version 20260813091522000 is defined twice - " <>
          "#{inspect(first)} (app/migrations/20260813091522000.ex) and " <>
          "#{inspect(second)} (app/migrations/20260813091522000.ex)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        from_modules!([first, second])
      end
    end

    test "rejects a library's migration and the app's defining the same version" do
      app_module = compile_migration("20260813091522000", "create_entity_type MyApp.Task")

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      library_module = Module.concat(random_module(), "V20260813091522000")

      library_code = """
      defmodule #{inspect(library_module)} do
        use Hologram.Migration

        create_entity_type MyLibrary.Tag
      end
      """

      library_path = "deps/my_library/app/migrations/20260813091522000.ex"
      Code.compile_string(library_code, library_path)

      expected_msg =
        "migration version 20260813091522000 is defined twice - " <>
          "#{inspect(library_module)} (#{library_path}) and " <>
          "#{inspect(app_module)} (app/migrations/20260813091522000.ex)"

      assert_error Hologram.CompileError, expected_msg, fn ->
        from_modules!([library_module, app_module])
      end
    end
  end

  describe "from_modules!/1, the migration draft" do
    test "orders the draft after the finalized migrations" do
      draft = compile_migration("draft", "create_entity_type MyApp.Note")
      finalized = compile_migration("20260813091522000", "create_entity_type MyApp.Task")

      assert [%{version: "20260813091522000"}, %{version: :draft, module: ^draft}] =
               from_modules!([draft, finalized])
    end
  end

  describe "draft/1" do
    test "returns the draft among the given modules" do
      draft = compile_migration("draft", "create_entity_type MyApp.Note")
      finalized = compile_migration("20260813091522000", "create_entity_type MyApp.Task")

      assert %{version: :draft, module: ^draft} = draft([finalized, draft])
    end

    test "returns nil when none of the given modules is a draft" do
      finalized = compile_migration("20260813091522000", "create_entity_type MyApp.Task")

      assert draft([finalized]) == nil
    end

    test "refuses two drafts, naming both files" do
      first = compile_migration("draft", "create_entity_type MyApp.Note")

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      second = Module.concat(random_module(), "Draft")

      second_code = """
      defmodule #{inspect(second)} do
        use Hologram.Migration

        create_entity_type MyApp.Tag
      end
      """

      second_path = "apps/my_other_app/app/migrations/draft.ex"
      Code.compile_string(second_code, second_path)

      expected_msg =
        "the project has 2 migration drafts, and it can have one - " <>
          "#{inspect(first)} (app/migrations/draft.ex), " <>
          "#{inspect(second)} (#{second_path}) - " <>
          "move their ops into one of them and delete the others"

      assert_error Hologram.CompileError, expected_msg, fn ->
        draft([first, second])
      end
    end
  end

  describe "validate_no_draft!/2" do
    setup do
      [
        migrations: [
          %{version: "20260813091522000", path: "app/migrations/20260813091522000.ex", ops: []},
          %{version: :draft, path: "app/migrations/draft.ex", ops: []}
        ]
      ]
    end

    test "refuses the draft in a prod build", %{migrations: migrations} do
      expected_msg =
        "app/migrations/draft.ex is a migration draft - finalize it with " <>
          "mix holo.gen.migration --finalize"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_no_draft!(migrations, :prod)
      end
    end

    test "refuses the draft in any build but dev and test", %{migrations: migrations} do
      assert_raise Hologram.CompileError, ~r/is a migration draft/, fn ->
        validate_no_draft!(migrations, :staging)
      end
    end

    test "accepts the draft in a dev build", %{migrations: migrations} do
      assert validate_no_draft!(migrations, :dev) == :ok
    end

    test "accepts the draft in a test build", %{migrations: migrations} do
      assert validate_no_draft!(migrations, :test) == :ok
    end

    test "accepts finalized migrations in a prod build", %{migrations: [finalized | _draft]} do
      assert validate_no_draft!([finalized], :prod) == :ok
    end
  end

  describe "list!/0" do
    test "returns an empty list for the project, which defines no migration" do
      assert list!() == []
    end
  end

  describe "list!/1" do
    test "returns the finalized migrations among the given modules, leaving the draft out" do
      draft = compile_migration("draft", "create_entity_type MyApp.Note")
      second = compile_migration("20260813091523000", "create_entity_type MyApp.Tag")
      first = compile_migration("20260813091522000", "create_entity_type MyApp.Task")

      assert [%{module: ^first}, %{module: ^second}] = list!([draft, second, first])
    end
  end

  describe "validate_draft_in_app!/2" do
    test "accepts no draft" do
      assert validate_draft_in_app!(nil, :my_app) == :ok
    end

    test "accepts a draft the given app owns" do
      draft = %{module: Hologram.Migration.Loader, path: "app/migrations/draft.ex"}

      assert validate_draft_in_app!(draft, :hologram) == :ok
    end

    test "accepts a draft module no loaded app owns" do
      draft = compile_migration("draft", "create_entity_type MyApp.Note")

      assert validate_draft_in_app!(%{module: draft, path: "app/migrations/draft.ex"}, :hologram) ==
               :ok
    end

    test "refuses a draft another app owns, naming its file and its app" do
      draft = %{module: Postgrex, path: "app/migrations/draft.ex"}

      expected_msg =
        "the migration draft app/migrations/draft.ex is in the :postgrex app, not in the " <>
          ":hologram app this runs on - run it from the :postgrex app, which holds the draft"

      assert_error RuntimeError, expected_msg, fn -> validate_draft_in_app!(draft, :hologram) end
    end
  end

  describe "validate_project_draft_in_app!/0" do
    test "accepts the project's migrations" do
      assert validate_project_draft_in_app!() == :ok
    end
  end

  describe "migrations_dir!/0" do
    test "refuses a project that does not compile app/migrations/" do
      expected_msg =
        "the project does not compile app/migrations/, where migration modules live - " <>
          "add \"app\" to elixirc_paths in mix.exs"

      assert_error RuntimeError, expected_msg, fn -> migrations_dir!() end
    end
  end

  describe "unresolved/1" do
    test "returns the resolve! ops" do
      resolve_op = %{
        op: :resolve!,
        entity_type: MyApp.Task,
        kind: :attributes,
        payload: [deleted: [:name], added: [:title]],
        line: 5
      }

      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Task,
          name: :priority,
          type: :integer,
          opts: [backfill: 0],
          line: 4
        },
        resolve_op
      ]

      assert unresolved(ops) == [resolve_op]
    end

    test "returns an empty list when no op demands resolution" do
      assert unresolved([%{op: :delete_entity_type, entity_type: MyApp.Archive, line: 3}]) == []
    end
  end

  describe "unresolved_entries/1" do
    test "returns the resolve! ops of the migrations with their paths, in history order" do
      first_op = %{op: :resolve!, kind: :entity_types, payload: [], line: 4}
      second_op = %{op: :resolve!, entity_type: MyApp.Task, kind: :fill, payload: [], line: 5}

      migrations = [
        %{
          version: "20260813091522000",
          path: "app/migrations/20260813091522000.ex",
          ops: [%{op: :create_entity_type, entity_type: MyApp.Task, line: 4}]
        },
        %{
          version: "20260813142237000",
          path: "app/migrations/20260813142237000.ex",
          ops: [first_op]
        },
        %{
          version: "20260814080000000",
          path: "app/migrations/20260814080000000.ex",
          ops: [second_op]
        }
      ]

      assert unresolved_entries(migrations) == [
               {"app/migrations/20260813142237000.ex", first_op},
               {"app/migrations/20260814080000000.ex", second_op}
             ]
    end
  end

  describe "unresolved_lines/1" do
    test "returns one line per entry with its location and kind" do
      entries = [
        {"app/migrations/20260813142237000.ex", %{op: :resolve!, kind: :entity_types, line: 4}},
        {"app/migrations/20260814080000000.ex", %{op: :resolve!, kind: :fill, line: 5}}
      ]

      assert unresolved_lines(entries) ==
               "  app/migrations/20260813142237000.ex:4 - :entity_types\n" <>
                 "  app/migrations/20260814080000000.ex:5 - :fill"
    end
  end

  describe "validate_resolved!/2" do
    setup do
      [
        migrations: [
          %{
            version: "20260813091522000",
            path: "app/migrations/20260813091522000.ex",
            ops: [%{op: :create_entity_type, entity_type: MyApp.Task, line: 4}]
          },
          %{
            version: "20260813142237000",
            path: "app/migrations/20260813142237000.ex",
            ops: [%{op: :resolve!, kind: :entity_types, payload: [], line: 4}]
          }
        ]
      ]
    end

    test "refuses an unresolved migration in a prod build", %{migrations: migrations} do
      expected_msg =
        normalize_newlines("""
        the migrations have unanswered questions, and a prod build refuses them:
          app/migrations/20260813142237000.ex:4 - :entity_types
        Write the ops that express what happened, delete the resolve! lines, then run mix holo.gen.migration.\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_resolved!(migrations, :prod)
      end
    end

    test "refuses an unresolved migration in any build but dev and test", %{
      migrations: migrations
    } do
      assert_raise Hologram.CompileError, ~r/a staging build refuses them/, fn ->
        validate_resolved!(migrations, :staging)
      end
    end

    test "accepts an unresolved migration in a dev build", %{migrations: migrations} do
      assert validate_resolved!(migrations, :dev) == :ok
    end

    test "accepts an unresolved migration in a test build", %{migrations: migrations} do
      assert validate_resolved!(migrations, :test) == :ok
    end

    test "accepts resolved migrations in a prod build", %{migrations: [resolved | _unresolved]} do
      assert validate_resolved!([resolved], :prod) == :ok
    end
  end

  describe "validate_migrations_compiled!/2" do
    setup do
      app_dir =
        Path.join([Reflection.tmp_dir(), "tests", "migration", "loader", random_string()])

      on_exit(fn -> File.rm_rf!(app_dir) end)

      %{app_dir: app_dir}
    end

    test "refuses migration files the given elixirc_paths leave out", %{app_dir: app_dir} do
      write_migrations_dir_file!(app_dir, "20260813091522000.ex")

      expected_msg =
        "app/migrations/ holds migration files, but this build does not compile the " <>
          "directory, so the app would ship without its migrations - add \"app\" to " <>
          "elixirc_paths in mix.exs, for every environment"

      assert_error Hologram.CompileError, expected_msg, fn ->
        validate_migrations_compiled!(app_dir, ["lib"])
      end
    end

    test "passes migration files compiled through app/", %{app_dir: app_dir} do
      write_migrations_dir_file!(app_dir, "20260813091522000.ex")

      assert validate_migrations_compiled!(app_dir, ["app", "lib"]) == :ok
    end

    test "passes migration files compiled through app/migrations/ itself", %{app_dir: app_dir} do
      write_migrations_dir_file!(app_dir, "20260813091522000.ex")

      assert validate_migrations_compiled!(app_dir, ["app/migrations/", "lib"]) == :ok
    end

    test "passes a directory holding no migration file", %{app_dir: app_dir} do
      write_migrations_dir_file!(app_dir, ".gitkeep")

      assert validate_migrations_compiled!(app_dir, ["lib"]) == :ok
    end

    test "passes an app without the directory", %{app_dir: app_dir} do
      assert validate_migrations_compiled!(app_dir, ["lib"]) == :ok
    end
  end

  describe "validate_migrations_compiled!/1" do
    setup do
      app_dir =
        Path.join([Reflection.tmp_dir(), "tests", "migration", "loader", random_string()])

      on_exit(fn -> File.rm_rf!(app_dir) end)

      %{app_dir: app_dir}
    end

    test "refuses migration files the project's elixirc_paths leave out", %{app_dir: app_dir} do
      write_migrations_dir_file!(app_dir, "20260813091522000.ex")

      assert_raise Hologram.CompileError, ~r/app\/migrations\/ holds migration files/, fn ->
        validate_migrations_compiled!(app_dir)
      end
    end

    test "passes the OTP app by default, whose app/migrations/ does not exist" do
      assert validate_migrations_compiled!() == :ok
    end
  end

  describe "verify_rename_order!/2" do
    test "passes a file whose rename precedes every reference to the renamed entity" do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Sketch,
          name: :summary,
          type: :string,
          opts: [],
          line: 4
        },
        %{op: :delete_entity_type, entity_type: MyApp.Archive, line: 5}
      ]

      assert verify_rename_order!(ops, "app/migrations/20260813091522000.ex") == :ok
    end

    test "passes a file without renames" do
      ops = [%{op: :delete_entity_type, entity_type: MyApp.Archive, line: 3}]

      assert verify_rename_order!(ops, "app/migrations/20260813091522000.ex") == :ok
    end

    test "passes a file that creates the entity before renaming it, using the old name in between" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Draft, line: 3},
        %{
          op: :add_attribute,
          entity_type: MyApp.Draft,
          name: :summary,
          type: :string,
          opts: [],
          line: 4
        },
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 6}
      ]

      assert verify_rename_order!(ops, "app/migrations/20260813091522000.ex") == :ok
    end

    test "passes a file that renames an entity to a name before renaming it away again" do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3},
        %{op: :delete_attribute, entity_type: MyApp.Sketch, name: :summary, line: 4},
        %{op: :rename_entity_type, from: MyApp.Sketch, to: MyApp.Plan, line: 5}
      ]

      assert verify_rename_order!(ops, "app/migrations/20260813091522000.ex") == :ok
    end

    test "passes a file that creates a new entity by the name it renamed away, using it from there on" do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Journey, line: 3},
        %{op: :create_entity_type, entity_type: MyApp.Trip, line: 4},
        %{
          op: :add_attribute,
          entity_type: MyApp.Trip,
          name: :city,
          type: :string,
          opts: [],
          line: 5
        }
      ]

      assert verify_rename_order!(ops, "app/migrations/20260813091522000.ex") == :ok
    end

    test "passes a file that renames another entity to the name it renamed away, using it from there on" do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Journey, line: 3},
        %{op: :rename_entity_type, from: MyApp.Tour, to: MyApp.Trip, line: 4},
        %{op: :delete_attribute, entity_type: MyApp.Trip, name: :city, line: 5}
      ]

      assert verify_rename_order!(ops, "app/migrations/20260813091522000.ex") == :ok
    end

    test "rejects an op scoped to the renamed-away name before a new entity takes it" do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Journey, line: 3},
        %{op: :delete_attribute, entity_type: MyApp.Trip, name: :city, line: 4},
        %{op: :create_entity_type, entity_type: MyApp.Trip, line: 5}
      ]

      expected_msg =
        "app/migrations/20260813091522000.ex:4 references MyApp.Trip, renamed on line 3 - " <>
          "use MyApp.Journey"

      assert_error Hologram.CompileError, expected_msg, fn ->
        verify_rename_order!(ops, "app/migrations/20260813091522000.ex")
      end
    end

    test "rejects an op scoped to the pre-rename name after the rename of an entity the file creates" do
      ops = [
        %{op: :create_entity_type, entity_type: MyApp.Draft, line: 3},
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 4},
        %{op: :delete_attribute, entity_type: MyApp.Draft, name: :summary, line: 5}
      ]

      expected_msg =
        "app/migrations/20260813091522000.ex:5 references MyApp.Draft, renamed on line 4 - " <>
          "use MyApp.Sketch"

      assert_error Hologram.CompileError, expected_msg, fn ->
        verify_rename_order!(ops, "app/migrations/20260813091522000.ex")
      end
    end

    test "passes a file that updates an entity it doesn't create before renaming it" do
      ops = [
        %{
          op: :add_attribute,
          entity_type: MyApp.Trip,
          name: :city,
          type: :string,
          opts: [],
          line: 4
        },
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Journey, line: 7}
      ]

      assert verify_rename_order!(ops, "app/migrations/20260813091522000.ex") == :ok
    end

    test "rejects an op scoped to the old name after the rename of an entity it updated before" do
      ops = [
        %{op: :delete_attribute, entity_type: MyApp.Trip, name: :city, line: 4},
        %{op: :rename_entity_type, from: MyApp.Trip, to: MyApp.Journey, line: 5},
        %{op: :delete_attribute, entity_type: MyApp.Trip, name: :title, line: 6}
      ]

      expected_msg =
        "app/migrations/20260813091522000.ex:6 references MyApp.Trip, renamed on line 5 - " <>
          "use MyApp.Journey"

      assert_error Hologram.CompileError, expected_msg, fn ->
        verify_rename_order!(ops, "app/migrations/20260813091522000.ex")
      end
    end

    test "rejects a user entity type op naming the pre-rename name" do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3},
        %{op: :set_user_entity_type, entity_type: MyApp.Draft, line: 4}
      ]

      expected_msg =
        "app/migrations/20260813091522000.ex:4 references MyApp.Draft, renamed on line 3 - " <>
          "use MyApp.Sketch"

      assert_error Hologram.CompileError, expected_msg, fn ->
        verify_rename_order!(ops, "app/migrations/20260813091522000.ex")
      end
    end

    test "rejects a relationship targeting the pre-rename name" do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch, line: 3},
        %{
          op: :add_relationship,
          entity_type: MyApp.Task,
          name: :drafts,
          type: [MyApp.Draft],
          opts: [],
          line: 4
        }
      ]

      expected_msg =
        "app/migrations/20260813091522000.ex:4 references MyApp.Draft, renamed on line 3 - " <>
          "use MyApp.Sketch"

      assert_error Hologram.CompileError, expected_msg, fn ->
        verify_rename_order!(ops, "app/migrations/20260813091522000.ex")
      end
    end
  end
end
