defmodule Hologram.Migration.DraftWriterTest do
  # async: false - compile_draft/1 turns a compiler option on for the whole VM while it compiles.
  use Hologram.Test.BasicCase, async: false

  import ExUnit.CaptureIO
  import Hologram.Migration.Generator

  alias Hologram.Entity.Model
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
end
