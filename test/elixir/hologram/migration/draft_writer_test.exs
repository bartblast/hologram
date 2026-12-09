defmodule Hologram.Migration.DraftWriterTest do
  # async: false - compile_draft/1 turns a compiler option on for the whole VM while it compiles.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import Hologram.Migration.Generator

  alias Hologram.Entity.Model
  alias Hologram.Migration
  alias Hologram.Migration.Loader
  alias Hologram.Reflection

  @tmp_dir Path.join([Reflection.tmp_dir(), "tests", "migration", "draft_writer"])

  # The draft text, in the namespace of the given options, holding the given body under its use line.
  defp draft_source(opts, body) do
    normalize_newlines("""
    defmodule #{inspect(draft_module(opts))} do
      use Hologram.Migration

    #{indent(body)}
    end
    """)
  end

  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp draft_module(opts), do: Module.concat(opts[:namespace], Draft)

  defp file_exists?(opts, name) do
    opts
    |> file_path(name)
    |> File.exists?()
  end

  defp file_path(opts, name), do: Path.join(opts[:dir], name)

  defp history(files) do
    files
    |> Enum.map(fn {version, body} -> compile_migration(version, body) end)
    |> Loader.from_modules!()
  end

  defp indent(body) do
    body
    |> normalize_newlines()
    |> String.trim_trailing()
    |> String.split("\n")
    |> Enum.map_join("\n", fn
      "" -> ""
      line -> "  " <> line
    end)
  end

  defp model(entities) do
    entries =
      Map.new(entities, fn {entity_type, entry_overrides} ->
        entry =
          Map.merge(%{attributes: [], relationships: [], roles: [], uniques: []}, entry_overrides)

        {entity_type, entry}
      end)

    %{Model.empty() | entity_types: entries}
  end

  # The directory a test's draft is written to, and a namespace no other test's modules use.
  defp opts!(test_dir) do
    dir = Path.join([@tmp_dir, test_dir, "app", "migrations"])

    File.rm_rf!(dir)
    File.mkdir_p!(dir)

    [dir: dir, namespace: random_module()]
  end

  # Writes the draft holding the given body and returns its migration, compiled from the file.
  defp write_draft(opts, body) do
    path = Path.join(opts[:dir], "draft.ex")

    File.write!(path, draft_source(opts, body))

    compile_draft(path)
  end

  # The options of opts!/1, with a test directory beside the migrations directory.
  defp test_file_opts!(test_dir) do
    test_files_dir = Path.join([@tmp_dir, test_dir, "test", "migrations"])

    File.rm_rf!(test_files_dir)

    test_dir
    |> opts!()
    |> Keyword.put(:test_dir, test_files_dir)
  end

  defp tasks_history do
    history([{"20260813091521000", "create_entity_type MyApp.Task"}])
  end

  describe "amend/4" do
    test "writes a new draft taking the finalized migrations to the model" do
      opts = opts!("new_draft")
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}})

      assert {:ok, path, []} = amend(tasks_history(), nil, current, opts)
      assert path == Path.join(opts[:dir], "draft.ex")

      assert File.read!(path) ==
               normalize_newlines("""
               defmodule #{inspect(draft_module(opts))} do
                 @moduledoc false

                 use Hologram.Migration

                 update_entity_type MyApp.Task do
                   add_attribute :title, :string, optional: true
                 end
               end
               """)
    end

    test "names a new draft's module after the namespace of the newest migration in the directory" do
      opts = opts!("newest_namespace")
      namespace = random_module()
      newest_path = Path.join(opts[:dir], "20260813091521000.ex")

      File.write!(newest_path, """
      defmodule #{inspect(namespace)}.V20260813091521000 do
        use Hologram.Migration

        create_entity_type MyApp.Task
      end
      """)

      [{newest, _bytecode}] = Code.compile_file(newest_path)
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}})

      assert {:ok, path, []} = amend(Loader.from_modules!([newest]), nil, current, opts)
      assert File.read!(path) =~ "defmodule #{inspect(namespace)}.Draft do"
    end

    test "returns :nothing_to_do when the finalized migrations and the draft produce the model" do
      opts = opts!("nothing_to_do")

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_attribute :title, :string, optional: true
        end
        """)

      source = File.read!(draft.path)
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}})

      assert amend(tasks_history(), draft, current, opts) == :nothing_to_do
      assert File.read!(draft.path) == source
    end

    test "writes the changes below the draft's own code and comments, which stay" do
      opts = opts!("appends")

      draft =
        write_draft(opts, """
        # Titles start empty.
        update_entity_type MyApp.Task do
          add_attribute :title, :string, optional: true
        end

        # A helper kept by hand.
        def helper, do: :kept
        """)

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:note, :string, [optional: true]}, {:title, :string, [optional: true]}]
          }
        })

      assert {:ok, path, []} = amend(tasks_history(), draft, current, opts)
      assert path == Path.join(opts[:dir], "draft.ex")

      expected = """
      # Titles start empty.
      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end

      # A helper kept by hand.
      def helper, do: :kept

      update_entity_type MyApp.Task do
        add_attribute :note, :string, optional: true
      end
      """

      assert File.read!(path) == draft_source(opts, expected)
    end

    # Dev applied the draft's last statement, so the changes can't go above it.
    test "writes the changes below the draft's last statement when its module's end shares its line" do
      opts = opts!("appends_end_on_statement_line")
      path = file_path(opts, "draft.ex")

      File.write!(
        path,
        normalize_newlines("""
        defmodule #{inspect(draft_module(opts))} do
          use Hologram.Migration

          update_entity_type MyApp.Task do
            add_attribute :title, :string, optional: true
          end end
        """)
      )

      draft = compile_draft(path)

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:note, :string, [optional: true]}, {:title, :string, [optional: true]}]
          }
        })

      assert {:ok, ^path, []} = amend(tasks_history(), draft, current, opts)

      expected = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end

      update_entity_type MyApp.Task do
        add_attribute :note, :string, optional: true
      end
      """

      assert File.read!(path) == draft_source(opts, expected)
    end

    test "keeps the CRLF line breaks of the draft, writing the changes with them too" do
      opts = opts!("appends_crlf")
      path = file_path(opts, "draft.ex")

      body = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end
      """

      crlf_source =
        opts
        |> draft_source(body)
        |> String.replace("\n", "\r\n")

      File.write!(path, crlf_source)

      draft = compile_draft(path)

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:note, :string, [optional: true]}, {:title, :string, [optional: true]}]
          }
        })

      assert {:ok, ^path, []} = amend(tasks_history(), draft, current, opts)

      expected = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end

      update_entity_type MyApp.Task do
        add_attribute :note, :string, optional: true
      end
      """

      crlf_expected =
        opts
        |> draft_source(expected)
        |> String.replace("\n", "\r\n")

      assert File.read!(path) == crlf_expected
    end

    test "writes the changes below the draft when the formatter writes the use with parens" do
      opts = opts!("appends_use_parens")

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_attribute :title, :string, optional: true
        end
        """)

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:note, :string, [optional: true]}, {:title, :string, [optional: true]}]
          }
        })

      format = fn text ->
        text
        |> Code.format_string!(locals_without_parens: Migration.locals_without_parens())
        |> IO.iodata_to_binary()
        |> Kernel.<>("\n")
        |> String.replace("use Hologram.Migration", "use(Hologram.Migration)")
      end

      assert {:ok, path, []} =
               amend(tasks_history(), draft, current, Keyword.put(opts, :format, format))

      expected = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end

      update_entity_type MyApp.Task do
        add_attribute :note, :string, optional: true
      end
      """

      assert File.read!(path) == draft_source(opts, expected)
    end

    test "writes the changes below the draft when its module and use are spelled with a leading Elixir" do
      opts = opts!("appends_rooted")
      path = Path.join(opts[:dir], "draft.ex")

      rooted = fn source ->
        source
        |> String.replace("defmodule ", "defmodule Elixir.")
        |> String.replace("use Hologram.Migration", "use Elixir.Hologram.Migration")
      end

      source =
        opts
        |> draft_source("""
        update_entity_type MyApp.Task do
          add_attribute :title, :string, optional: true
        end
        """)
        |> rooted.()

      File.write!(path, source)
      draft = compile_draft(path)

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:note, :string, [optional: true]}, {:title, :string, [optional: true]}]
          }
        })

      assert {:ok, ^path, []} = amend(tasks_history(), draft, current, opts)

      expected = """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end

      update_entity_type MyApp.Task do
        add_attribute :note, :string, optional: true
      end
      """

      expected_source =
        opts
        |> draft_source(expected)
        |> rooted.()

      assert File.read!(path) == expected_source
    end

    test "raises and leaves draft.ex as it is when it holds other text than the draft's" do
      opts = opts!("changed_draft")

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_attribute :title, :string, optional: true
        end
        """)

      saved =
        draft.path
        |> File.read!()
        |> String.replace(":title", ":headline")

      File.write!(draft.path, saved)

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:note, :string, [optional: true]}, {:title, :string, [optional: true]}]
          }
        })

      assert_raise RuntimeError, ~r/draft\.ex changed since it last compiled/, fn ->
        amend(tasks_history(), draft, current, opts)
      end

      assert File.read!(draft.path) == saved
    end

    # The amended text goes beside the draft first, so a write that fails, as one onto a full disk
    # would, never cuts the draft short. A directory where that text goes makes the write fail.
    test "raises and leaves draft.ex whole when the amended text can't be written" do
      opts = opts!("failed_write")

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_attribute :title, :string, optional: true
        end
        """)

      source = File.read!(draft.path)
      File.mkdir_p!(draft.path <> ".tmp")

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:note, :string, [optional: true]}, {:title, :string, [optional: true]}]
          }
        })

      assert_raise File.Error, fn -> amend(tasks_history(), draft, current, opts) end

      assert File.read!(draft.path) == source
    end

    test "returns the lines of the questions it writes" do
      opts = opts!("questions")

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_attribute :note, :string, optional: true
        end
        """)

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:note, :string, [optional: true]}, {:title, :string, []}]
          }
        })

      assert {:ok, path, [line]} = amend(tasks_history(), draft, current, opts)

      lines =
        path
        |> File.read!()
        |> String.split("\n")

      assert Enum.at(lines, line - 1) =~ ~r/^ +resolve! :fill, attributes: \[:title\]$/
      assert Enum.at(lines, 0) =~ "Draft do"
    end

    test "asks nothing about deleting an attribute the draft added" do
      opts = opts!("draft_born_delete")

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_attribute :note, :string, optional: true
        end
        """)

      assert {:ok, path, []} = amend(tasks_history(), draft, model(%{MyApp.Task => %{}}), opts)

      text = File.read!(path)

      assert text =~ "update_entity_type MyApp.Task do\n    delete_attribute :note\n  end\n"
      refute text =~ "RESOLVE"
    end

    test "still asks about deleting an attribute a finalized migration added" do
      opts = opts!("finalized_delete")

      finalized =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :note, :string, optional: true
           end
           """}
        ])

      draft = write_draft(opts, "update_entity_type MyApp.Task, do: nil")

      assert {:ok, _path, [_line]} = amend(finalized, draft, model(%{MyApp.Task => %{}}), opts)
    end

    test "asks nothing about deleting an entity type the draft created" do
      opts = opts!("draft_born_type_delete")
      draft = write_draft(opts, "create_entity_type MyApp.Note")

      assert {:ok, path, []} = amend(tasks_history(), draft, model(%{MyApp.Task => %{}}), opts)
      assert File.read!(path) =~ "\n  delete_entity_type MyApp.Note\nend\n"
    end

    test "follows what the draft added through its renames" do
      opts = opts!("draft_born_renamed")

      draft =
        write_draft(opts, """
        rename_entity_type MyApp.Task, MyApp.Job

        update_entity_type MyApp.Job do
          add_attribute :note, :string, optional: true
          rename_attribute :note, :memo
        end
        """)

      assert {:ok, path, []} = amend(tasks_history(), draft, model(%{MyApp.Job => %{}}), opts)
      assert File.read!(path) =~ "update_entity_type MyApp.Job do\n    delete_attribute :memo\n"
    end

    test "asks about deleting an attribute the draft deleted and added again" do
      opts = opts!("draft_readded")

      finalized =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :note, :string, optional: true
           end
           """}
        ])

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          delete_attribute :note
          add_attribute :note, :string, optional: true
        end
        """)

      assert {:ok, _path, [_line]} = amend(finalized, draft, model(%{MyApp.Task => %{}}), opts)
    end

    test "asks about deleting an attribute the draft renamed to a name the finalized ones give" do
      opts = opts!("draft_renamed_to_finalized_name")

      finalized =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :note, :string, optional: true
           end
           """}
        ])

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          delete_attribute :note
          add_attribute :draft_note, :string, optional: true
          rename_attribute :draft_note, :note
        end
        """)

      assert {:ok, _path, [_line]} = amend(finalized, draft, model(%{MyApp.Task => %{}}), opts)
    end

    test "asks about deleting an attribute of an entity type the draft deleted and created again" do
      opts = opts!("draft_recreated_type")

      finalized =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :note, :string, optional: true
           end
           """}
        ])

      draft =
        write_draft(opts, """
        delete_entity_type MyApp.Task

        create_entity_type MyApp.Task do
          add_attribute :note, :string, optional: true
        end
        """)

      assert {:ok, _path, [_line]} = amend(finalized, draft, model(%{MyApp.Task => %{}}), opts)
    end

    test "asks about deleting an attribute the draft deleted and added again under an entity type it renamed" do
      opts = opts!("draft_readded_renamed_type")

      finalized =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :note, :string, optional: true
           end
           """}
        ])

      draft =
        write_draft(opts, """
        rename_entity_type MyApp.Task, MyApp.Job

        update_entity_type MyApp.Job do
          delete_attribute :note
          add_attribute :note, :string, optional: true
        end
        """)

      assert {:ok, _path, [_line]} = amend(finalized, draft, model(%{MyApp.Job => %{}}), opts)
    end

    test "offers no old_clients_get in a rename question about an attribute the draft added" do
      opts = opts!("draft_born_rename_question")

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_attribute :note, :string, optional: true
        end
        """)

      current = model(%{MyApp.Task => %{attributes: [{:memo, :string, [optional: true]}]}})

      assert {:ok, path, [_line]} = amend(tasks_history(), draft, current, opts)

      text = File.read!(path)

      assert text =~ "resolve! :attributes, deleted: [:note], added: [:memo]"
      refute text =~ "old_clients_get"
    end

    test "offers old_clients_get in an entity types question only for the types before the draft" do
      opts = opts!("draft_born_type_rename_question")
      draft = write_draft(opts, "create_entity_type MyApp.Note")

      assert {:ok, path, [_line]} =
               amend(tasks_history(), draft, model(%{MyApp.Job => %{}}), opts)

      text = File.read!(path)

      assert text =~ "delete_entity_type MyApp.Task, old_clients_get: []"
      refute text =~ "MyApp.Note, old_clients_get"
      refute text =~ "the user entity type"
    end

    test "writes no note about tabs opened before the deploy for an attribute the draft added" do
      opts = opts!("draft_born_old_tabs")

      draft =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_attribute :rank, :integer, default: 0
        end
        """)

      current = model(%{MyApp.Task => %{attributes: [{:rank, :integer, [optional: true]}]}})

      assert {:ok, path, []} = amend(tasks_history(), draft, current, opts)

      text = File.read!(path)

      assert text =~ "update_attribute :rank"
      refute text =~ "Tabs opened before the deploy"
    end
  end

  describe "compile_draft/1" do
    test "compiles the draft over its loaded module and returns its migration" do
      opts = opts!("compile")

      write_draft(opts, "create_entity_type MyApp.Note")

      path = Path.join(opts[:dir], "draft.ex")

      File.write!(path, draft_source(opts, "create_entity_type MyApp.Memo"))

      stderr =
        capture_io(:stderr, fn ->
          migration = compile_draft(path)

          assert migration.version == :draft
          assert migration.module == draft_module(opts)
          assert [%{op: :create_entity_type, entity_type: MyApp.Memo}] = migration.ops
        end)

      refute stderr =~ "redefining module"
    end

    test "raises on a failing compile and leaves the file in place" do
      opts = opts!("compile_error")
      path = Path.join(opts[:dir], "draft.ex")
      source = draft_source(opts, "update_entity_type MyApp.Task do\n  add_attribute :x\nend")

      File.write!(path, source)

      capture_io(:stderr, fn ->
        assert_raise Hologram.CompileError, fn -> compile_draft(path) end
      end)

      assert File.read!(path) == source
    end
  end

  describe "finalize_draft/4" do
    # A UTC timestamp whose version is 20260813091522123, after tasks_history/0's.
    @timestamp ~U[2026-08-13 09:15:22.123456Z]

    @tag :database
    test "renames the draft after the version and its module, keeping comments, and verifies it" do
      opts = opts!("finalize")

      write_draft(opts, """
      # Notes are short.
      update_entity_type MyApp.Task do
        # The title shows in lists.
        add_attribute :title, :string, optional: true
      end
      """)

      current = model(%{MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}})

      migration = finalize_draft(tasks_history(), current, @timestamp, opts)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      module = Module.concat(opts[:namespace], V20260813091522123)
      path = file_path(opts, "20260813091522123.ex")

      assert migration.version == "20260813091522123"
      assert migration.module == module
      assert [%{op: :add_attribute, name: :title}] = migration.ops

      assert File.ls!(opts[:dir]) == ["20260813091522123.ex"]

      assert File.read!(path) ==
               normalize_newlines("""
               defmodule #{inspect(module)} do
                 use Hologram.Migration

                 # Notes are short.
                 update_entity_type MyApp.Task do
                   # The title shows in lists.
                   add_attribute :title, :string, optional: true
                 end
               end
               """)
    end

    @tag :database
    test "writes the migration apart from a written file a finalize left linked to a file" do
      opts = opts!("finalize_written_left")
      linked_path = file_path(opts, "linked.txt")

      File.write!(linked_path, "kept")
      File.ln!(linked_path, file_path(opts, "draft.ex.writing"))
      write_draft(opts, "create_entity_type MyApp.Memo")

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      migration = finalize_draft(tasks_history(), current, @timestamp, opts)

      assert migration.version == "20260813091522123"
      assert File.read!(linked_path) == "kept"

      file_names =
        opts[:dir]
        |> File.ls!()
        |> Enum.sort()

      assert file_names == ["20260813091522123.ex", "linked.txt"]
    end

    @tag :database
    test "bumps the version by a millisecond while a file or a finalized migration takes it" do
      opts = opts!("finalize_bump")

      finalized =
        tasks_history() ++ history([{"20260813091522123", "create_entity_type MyApp.Note"}])

      taken_path = file_path(opts, "20260813091522124.ex")
      File.write!(taken_path, "")
      write_draft(opts, "create_entity_type MyApp.Memo")

      current = model(%{MyApp.Memo => %{}, MyApp.Note => %{}, MyApp.Task => %{}})

      migration = finalize_draft(finalized, current, @timestamp, opts)

      assert migration.version == "20260813091522125"
      assert file_exists?(opts, "20260813091522125.ex")
    end

    @tag :database
    test "takes a version after the newest finalized migration's when the clock is behind it" do
      opts = opts!("finalize_after_newest")
      finalized = history([{"20260813091530500", "create_entity_type MyApp.Task"}])

      write_draft(opts, "create_entity_type MyApp.Memo")

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      migration = finalize_draft(finalized, current, @timestamp, opts)

      assert migration.version == "20260813091530501"
    end

    test "refuses a draft holding no ops and leaves it as it was" do
      opts = opts!("finalize_no_ops")
      draft_path = file_path(opts, "draft.ex")

      write_draft(opts, "# Nothing yet.")
      source = File.read!(draft_path)

      assert_raise RuntimeError, ~r/draft\.ex holds no ops, so there's nothing to finalize/, fn ->
        finalize_draft(tasks_history(), model(%{MyApp.Task => %{}}), @timestamp, opts)
      end

      assert File.read!(draft_path) == source
      assert File.ls!(opts[:dir]) == ["draft.ex"]
    end

    test "names the draft, not the renamed copy, when the copy fails to compile" do
      opts = opts!("finalize_compile_fails")
      draft_path = file_path(opts, "draft.ex")

      # The file references the entity type by the name it renames away, which fails its compile.
      source =
        draft_source(opts, """
        rename_entity_type MyApp.Task, MyApp.Item

        update_entity_type MyApp.Task do
          add_attribute :title, :string, optional: true
        end
        """)

      File.write!(draft_path, source)

      capture_io(:stderr, fn ->
        error =
          assert_raise RuntimeError, fn ->
            finalize_draft(tasks_history(), model(%{MyApp.Item => %{}}), @timestamp, opts)
          end

        assert error.message =~ "#{Path.relative_to_cwd(draft_path)}:7 references MyApp.Task"
        refute error.message =~ "migration_finalize"
      end)

      assert File.read!(draft_path) == source
      assert File.ls!(opts[:dir]) == ["draft.ex"]
    end

    test "unloads the modules nested in the renamed module when its compile fails" do
      opts = opts!("finalize_nested_module")
      draft_path = file_path(opts, "draft.ex")

      # A migration defining a module fails its compile once the nested module has loaded.
      source =
        draft_source(opts, """
        defmodule Texts do
          def summary(_record), do: ""
        end

        create_entity_type MyApp.Memo
        """)

      File.write!(draft_path, source)

      capture_io(:stderr, fn ->
        assert_raise RuntimeError, ~r/draft\.ex - defines a module besides the migration/, fn ->
          finalize_draft(tasks_history(), model(%{MyApp.Memo => %{}}), @timestamp, opts)
        end
      end)

      assert File.read!(draft_path) == source

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      module = Module.concat(opts[:namespace], V20260813091522123)
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      nested = Module.concat(module, Texts)

      refute :code.is_loaded(module)
      refute :code.is_loaded(nested)
    end

    @tag :database
    test "leaves no renamed file beside a draft it can't read" do
      opts = opts!("finalize_unreadable")
      draft_path = file_path(opts, "draft.ex")

      write_draft(opts, "create_entity_type MyApp.Memo")

      # Formatting the renamed text turns the draft into a directory holding a file, which can't be
      # read.
      format = fn text ->
        File.rm!(draft_path)

        draft_path
        |> Path.join("kept")
        |> File.mkdir_p!()

        text
      end

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      assert_raise File.Error, fn ->
        finalize_draft(tasks_history(), current, @timestamp, [{:format, format} | opts])
      end

      assert File.ls!(opts[:dir]) == ["draft.ex"]
      assert File.ls!(draft_path) == ["kept"]
    end

    @tag :database
    test "keeps a draft saved while it was being finalized and installs nothing" do
      opts = opts!("finalize_draft_saved")
      draft_path = file_path(opts, "draft.ex")

      write_draft(opts, "create_entity_type MyApp.Memo")
      saved = draft_source(opts, "create_entity_type MyApp.Note")

      # Formatting the renamed text saves the draft anew, as an editor might during the check.
      format = fn text ->
        File.write!(draft_path, saved)
        text
      end

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      assert_raise RuntimeError, ~r/draft\.ex changed while it was being finalized/, fn ->
        finalize_draft(tasks_history(), current, @timestamp, [{:format, format} | opts])
      end

      assert File.read!(draft_path) == saved
      assert File.ls!(opts[:dir]) == ["draft.ex"]

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      module = Module.concat(opts[:namespace], V20260813091522123)
      refute :code.is_loaded(module)
    end

    @tag :database
    test "keeps a file taking the version while the draft was being finalized, and the draft" do
      opts = opts!("finalize_version_taken")
      draft_path = file_path(opts, "draft.ex")
      taken_path = file_path(opts, "20260813091522123.ex")

      write_draft(opts, "create_entity_type MyApp.Memo")
      source = File.read!(draft_path)

      # Formatting the renamed text writes a file at its version, as a pull during the check might.
      format = fn text ->
        File.write!(taken_path, "pulled")
        text
      end

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      assert_raise RuntimeError,
                   ~r/20260813091522123\.ex appeared while the draft was being finalized/,
                   fn ->
                     finalize_draft(tasks_history(), current, @timestamp, [
                       {:format, format} | opts
                     ])
                   end

      assert File.read!(taken_path) == "pulled"
      assert File.read!(draft_path) == source

      file_names =
        opts[:dir]
        |> File.ls!()
        |> Enum.sort()

      assert file_names == ["20260813091522123.ex", "draft.ex"]
    end

    @tag :database
    test "puts the draft back and leaves no finalized file when the compile at its path fails" do
      opts = opts!("finalize_install_compile_fails")
      draft_path = file_path(opts, "draft.ex")

      # The module body raises outside the scratch directory the copy is verified in, so only the
      # compile of the finalized file at its path fails.
      source =
        draft_source(opts, """
        if not String.contains?(__DIR__, "migration_finalize") do
          raise "compiled outside the scratch directory"
        end

        create_entity_type MyApp.Memo
        """)

      File.write!(draft_path, source)

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      capture_io(:stderr, fn ->
        assert_raise RuntimeError, ~r/compiled outside the scratch directory/, fn ->
          finalize_draft(tasks_history(), current, @timestamp, opts)
        end
      end)

      assert File.read!(draft_path) == source
      assert File.ls!(opts[:dir]) == ["draft.ex"]
    end

    test "refuses to finalize beside a draft a stopped finalize left aside" do
      opts = opts!("finalize_stranded")
      draft_path = file_path(opts, "draft.ex")

      write_draft(opts, "create_entity_type MyApp.Memo")
      File.write!(draft_path <> ".finalizing", "stranded")

      assert_raise RuntimeError,
                   ~r/draft\.ex\.finalizing is a draft an earlier finalize moved aside/,
                   fn ->
                     finalize_draft(
                       tasks_history(),
                       model(%{MyApp.Memo => %{}}),
                       @timestamp,
                       opts
                     )
                   end

      assert File.read!(draft_path <> ".finalizing") == "stranded"

      file_names =
        opts[:dir]
        |> File.ls!()
        |> Enum.sort()

      assert file_names == ["draft.ex", "draft.ex.finalizing"]
    end

    @tag :database
    test "leaves the draft as it was when the verification fails" do
      opts = opts!("finalize_verify_fails")
      draft_path = file_path(opts, "draft.ex")

      write_draft(opts, "create_entity_type MyApp.Memo")
      source = File.read!(draft_path)

      # The draft doesn't produce this model.
      current = model(%{MyApp.Note => %{}, MyApp.Task => %{}})

      assert_raise RuntimeError,
                   ~r/^shadow verification failed - replaying the migration history does not produce the data model's schema/,
                   fn ->
                     finalize_draft(tasks_history(), current, @timestamp, opts)
                   end

      assert File.read!(draft_path) == source
      assert File.ls!(opts[:dir]) == ["draft.ex"]

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      module = Module.concat(opts[:namespace], V20260813091522123)
      refute :code.is_loaded(module)
    end

    @tag :database
    test "writes the finalized migration's starting test file into the test directory" do
      opts = test_file_opts!("finalize_test_file")

      write_draft(opts, """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end
      """)

      current = model(%{MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}})

      migration = finalize_draft(tasks_history(), current, @timestamp, opts)

      module = inspect(migration.module)
      test_path = Path.join(opts[:test_dir], "20260813091522123_test.exs")

      expected = """
      defmodule #{module}Test do
        use Hologram.Test.MigrationCase, migration: #{module}

        # Each test gives a row with the fields it needs and compares what comes back. See
        # Hologram.Test.MigrationCase for the shape of a row and what raises.
        #
        # What the migration does to a row, given as the model had it before the migration:
        #
        #     assert up(MyApp.Task, %{...}) == %{...}
        #
        # What a tab opened before the deploy gets for a row the migration left, given as the model has
        # it after the migration:
        #
        #     assert down(MyApp.Task, %{...}) == %{...}
        #
        # For a migration that should keep everything, like a rename, a round trip, the two composed:
        #
        #     row = %{...}
        #
        #     assert up(MyApp.Task, down(MyApp.Task, row)) == row
      end
      """

      assert File.read!(test_path) == normalize_newlines(expected)

      assert [{test_module, _bytecode}] = Code.compile_file(test_path)
      assert test_module.__hologram_migration_case__() == migration.module
    end

    @tag :database
    test "wraps the starting test file's comments at the project's line length" do
      formatter_opts = [line_length: 72, locals_without_parens: Migration.locals_without_parens()]

      format = fn text ->
        IO.iodata_to_binary([Code.format_string!(text, formatter_opts), "\n"])
      end

      opts =
        "finalize_test_file_line_length"
        |> test_file_opts!()
        |> Keyword.merge(format: format, formatter_opts: formatter_opts)

      write_draft(opts, """
      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end
      """)

      current = model(%{MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}})

      migration = finalize_draft(tasks_history(), current, @timestamp, opts)

      module = inspect(migration.module)
      test_path = Path.join(opts[:test_dir], "20260813091522123_test.exs")
      text = File.read!(test_path)

      expected = """
      defmodule #{module}Test do
        use Hologram.Test.MigrationCase,
          migration: #{module}

        # Each test gives a row with the fields it needs and compares what
        # comes back. See Hologram.Test.MigrationCase for the shape of a row
        # and what raises.
        #
        # What the migration does to a row, given as the model had it before
        # the migration:
        #
        #     assert up(MyApp.Task, %{...}) == %{...}
        #
        # What a tab opened before the deploy gets for a row the migration
        # left, given as the model has it after the migration:
        #
        #     assert down(MyApp.Task, %{...}) == %{...}
        #
        # For a migration that should keep everything, like a rename, a round
        # trip, the two composed:
        #
        #     row = %{...}
        #
        #     assert up(MyApp.Task, down(MyApp.Task, row)) == row
      end
      """

      assert text == normalize_newlines(expected)

      assert format.(text) == text
    end

    @tag :database
    test "shows a type the migration keeps in the starting test file" do
      opts = test_file_opts!("finalize_kept_type_test_file")

      write_draft(opts, """
      create_entity_type MyApp.Memo

      update_entity_type MyApp.Task do
        add_attribute :title, :string, optional: true
      end
      """)

      # MyApp.Memo is new and MyApp.Task kept, so the comment shows MyApp.Task, which both
      # functions take.
      current =
        model(%{
          MyApp.Memo => %{},
          MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}
        })

      finalize_draft(tasks_history(), current, @timestamp, opts)

      assert opts[:test_dir]
             |> Path.join("20260813091522123_test.exs")
             |> File.read!()
             |> String.contains?("up(MyApp.Task, down(MyApp.Task, row))")
    end

    @tag :database
    test "takes the next version when a test file holds the one the timestamp gives" do
      opts = test_file_opts!("finalize_test_file_taken")
      taken_path = Path.join(opts[:test_dir], "20260813091522123_test.exs")

      File.mkdir_p!(opts[:test_dir])
      File.write!(taken_path, "# kept")
      write_draft(opts, "create_entity_type MyApp.Memo")

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      migration = finalize_draft(tasks_history(), current, @timestamp, opts)

      assert migration.version == "20260813091522124"
      assert File.read!(taken_path) == "# kept"

      assert opts[:test_dir]
             |> Path.join("20260813091522124_test.exs")
             |> File.exists?()
    end

    @tag :database
    test "writes no test file without a test directory" do
      opts = opts!("finalize_no_test_file")
      write_draft(opts, "create_entity_type MyApp.Memo")

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      finalize_draft(tasks_history(), current, @timestamp, opts)

      assert @tmp_dir
             |> Path.join("finalize_no_test_file")
             |> File.ls!() == ["app"]
    end

    @tag :database
    test "leaves the draft as it was when the starting test file can't be written" do
      opts = test_file_opts!("finalize_unwritable_test_file")
      draft_path = file_path(opts, "draft.ex")

      opts[:test_dir]
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(opts[:test_dir], "")
      write_draft(opts, "create_entity_type MyApp.Memo")
      source = File.read!(draft_path)

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      assert_raise File.Error, fn ->
        finalize_draft(tasks_history(), current, @timestamp, opts)
      end

      assert File.read!(draft_path) == source
      assert File.ls!(opts[:dir]) == ["draft.ex"]
    end

    @tag :database
    test "keeps a test file that came in at the version when a later check fails" do
      opts = test_file_opts!("finalize_incoming_test_file")
      incoming_path = Path.join(opts[:test_dir], "20260813091522123_test.exs")
      write_draft(opts, "create_entity_type MyApp.Memo")

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      # A pull brings in a test file at the version after it was picked, then the check fails.
      applied? = fn _migration ->
        File.mkdir_p!(opts[:test_dir])
        File.write!(incoming_path, "# pulled")
        false
      end

      assert_raise RuntimeError, ~r/isn't the draft the dev database applied/, fn ->
        finalize_draft(
          tasks_history(),
          current,
          @timestamp,
          Keyword.put(opts, :applied?, applied?)
        )
      end

      assert File.read!(incoming_path) == "# pulled"
    end

    @tag :database
    test "doesn't write over a test file that came in at the version" do
      opts = test_file_opts!("finalize_incoming_test_file_kept")
      incoming_path = Path.join(opts[:test_dir], "20260813091522123_test.exs")
      draft_path = file_path(opts, "draft.ex")
      write_draft(opts, "create_entity_type MyApp.Memo")
      source = File.read!(draft_path)

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      applied? = fn _migration ->
        File.mkdir_p!(opts[:test_dir])
        File.write!(incoming_path, "# pulled")
        true
      end

      assert_raise File.Error, ~r/file already exists/, fn ->
        finalize_draft(
          tasks_history(),
          current,
          @timestamp,
          Keyword.put(opts, :applied?, applied?)
        )
      end

      assert File.read!(incoming_path) == "# pulled"
      assert File.read!(draft_path) == source
    end

    @tag :database
    test "writes no test file when the verification fails" do
      opts = test_file_opts!("finalize_verify_fails_test_file")
      write_draft(opts, "create_entity_type MyApp.Memo")

      # The draft doesn't produce this model.
      current = model(%{MyApp.Note => %{}, MyApp.Task => %{}})

      assert_raise RuntimeError, ~r/^shadow verification failed/, fn ->
        finalize_draft(tasks_history(), current, @timestamp, opts)
      end

      refute File.exists?(opts[:test_dir])
    end

    @tag :database
    test "removes the starting test file when the compile at the finalized path fails" do
      opts = test_file_opts!("finalize_install_fails_test_file")

      # The module body raises outside the scratch directory the copy is verified in, so only the
      # compile of the finalized file at its path fails, after the test file is written.
      source =
        draft_source(opts, """
        if not String.contains?(__DIR__, "migration_finalize") do
          raise "compiled outside the scratch directory"
        end

        create_entity_type MyApp.Memo
        """)

      opts
      |> file_path("draft.ex")
      |> File.write!(source)

      current = model(%{MyApp.Memo => %{}, MyApp.Task => %{}})

      capture_io(:stderr, fn ->
        assert_raise RuntimeError, ~r/compiled outside the scratch directory/, fn ->
          finalize_draft(tasks_history(), current, @timestamp, opts)
        end
      end)

      assert File.ls!(opts[:test_dir]) == []
    end
  end
end
