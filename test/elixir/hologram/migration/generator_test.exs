defmodule Hologram.Migration.GeneratorTest do
  # async: false - the tests shadow-verify against the scratch database, a per-suite singleton
  # (the configured name + "_shadow"), and compile_draft/1 turns a compiler option on for the whole VM
  # while it compiles.
  #
  # The tests tagged :database are the ones that shadow-verify: the verifier opens its own
  # connection to the server, so they need one, whatever the suite booted.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Migration.Generator

  alias Hologram.Entity.Model
  alias Hologram.Migration
  alias Hologram.Migration.Diff
  alias Hologram.Migration.Loader
  alias Hologram.Migration.ShadowVerifier
  alias Hologram.Reflection
  alias Hologram.Sync.Lens
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module68
  alias Hologram.Test.Fixtures.Job.Module1, as: JobModule1

  @tmp_dir Path.join([Reflection.tmp_dir(), "tests", "migration", "generator"])

  @module MyApp.Migrations.V20260813091522000

  # The given menu rows, last first, with the given menu line added: a row of its own, the
  # continuation of the last row, or nothing when it's prose.
  defp add_menu_line(line, rows) do
    case Regex.run(~r/^ *#(   |    +)(\S.*)$/, line, capture: :all_but_first) do
      ["   ", text] -> [text | rows]
      [_hang, text] when rows != [] -> [hd(rows) <> " " <> text | tl(rows)]
      _other -> rows
    end
  end

  # The given draft text without the notes on the ids a change of target keeps, for the tests about
  # where the lines go.
  defp drop_kept_id_notes(text) do
    String.replace(
      text,
      ~r/^ *(?:# If \S+ isn't \S+ renamed:\n *)?# The rows keep the ids.*?in(?:\s+#)?\s+place(?:\s+#)?\s+of(?:\s+#)?\s+this(?:\s+#)?\s+line\.\n/ms,
      ""
    )
  end

  # The draft with each question about a delete answered by the line at the given position in its
  # menu, by default the last one, the op with no old_clients_get. The formatter sets a question
  # apart with an empty line, which goes with it. A menu row wrapped onto more lines is joined
  # back, its continuation lines indented past the row's.
  defp answer_deletes(draft, position \\ -1) do
    question_regex =
      ~r/(?:(?<=\n)\n)?^( *)# RESOLVE: [^\n]*\n((?: *#[^\n]*\n)+) *resolve! :delete, [^\n]*$/m

    Regex.replace(question_regex, draft, fn _question, indent, menu ->
      menu
      |> String.split("\n")
      |> Enum.reduce([], &add_menu_line/2)
      |> Enum.reverse()
      |> Enum.at(position)
      |> then(&(indent <> hd(String.split(&1, "  - "))))
    end)
  end

  # Asserts that the draft at the given path takes the given finalized migrations to the model, and
  # that they build its schema with the draft finalized after them, and returns the draft.
  defp assert_builds(finalized, path, current, opts) do
    draft = compile_draft(path)

    assert amend(finalized, draft, current, opts) == :nothing_to_do

    finalized
    |> Enum.concat([%{draft | version: "99991231235959999"}])
    |> ShadowVerifier.verify!(current)

    draft
  end

  # Compiles the module the given plan renders to and returns its ops.
  defp compile_rendered(plan) do
    module = migration_module(random_module())

    plan
    |> render(module)
    |> Code.compile_string("app/migrations/20260813091522000.ex")

    module.__hologram_migration__().ops
  end

  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp draft_module(opts), do: Module.concat(opts[:namespace], Draft)

  defp history(files) do
    files
    |> Enum.map(fn {version, body} -> compile_migration(version, body) end)
    |> Loader.from_modules!()
  end

  # The lines of the given text longer than the given length.
  defp lines_over(text, length) do
    text
    |> String.split("\n")
    |> Enum.filter(&(String.length(&1) > length))
  end

  # The history and model of a draft whose comments run long: a note about a value added to an
  # enum, and a rename question.
  defp long_comments_case do
    migrations =
      history([
        {"20260813091521000",
         """
         create_entity_type MyApp.Task do
           add_attribute :level, :enum, values: [:low]
           add_attribute :title, :string
         end
         """}
      ])

    current =
      model(%{
        MyApp.Task => %{
          attributes: [{:level, :enum, [values: [:low, :high]]}, {:name, :string, []}]
        }
      })

    {migrations, current}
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

  defp module_text(module, body) do
    indented_body =
      body
      |> normalize_newlines()
      |> String.trim_trailing()
      |> String.split("\n")
      |> Enum.map_join("\n", fn
        "" -> ""
        line -> "  " <> line
      end)

    # Normalized as a whole: on Windows this file is checked out with CRLF line endings, so
    # the heredoc's own lines carry them, while the generator writes LF.
    normalize_newlines("""
    defmodule #{inspect(module)} do
      @moduledoc false

      use Hologram.Migration

    #{indented_body}
    end
    """)
  end

  # The directory a test's draft is written to, and a namespace no other test's modules use.
  defp opts!(test_dir) do
    dir = Path.join([@tmp_dir, test_dir, "app", "migrations"])

    File.rm_rf!(dir)
    File.mkdir_p!(dir)

    [dir: dir, namespace: random_module()]
  end

  # Writes the draft with the given body and returns its path and its compiled migration.
  defp write_draft(opts, body) do
    path = Path.join(opts[:dir], "draft.ex")
    File.write!(path, module_text(draft_module(opts), body))

    {path, compile_draft(path)}
  end

  # A draft adding a required :city to a type that predates it, with one default in one run and
  # other lines in the next. The add_attribute is on line 7, the given lines start on line 11.
  defp write_city_draft(opts, update_lines) do
    body = """
    update_entity_type MyApp.Address do
      add_attribute :city, :string, default: "Rome"
    end

    update_entity_type MyApp.Address do
    #{Enum.map_join(update_lines, "\n", &"  #{&1}")}
    end
    """

    {path, draft} = write_draft(opts, body)

    {path, body, draft}
  end

  # The module of the migration of version 20260813091522000 in the given namespace.
  defp migration_module(namespace) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    Module.concat(namespace, "V20260813091522000")
  end

  describe "amend/4" do
    @tag :database
    test "writes the migration taking the history to the model" do
      opts = opts!("writes_migration")
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      assert {:ok, path, []} = amend([], nil, current, opts)
      assert path == Path.join(opts[:dir], "draft.ex")

      expected = """
      create_entity_type MyApp.Task do
        add_attribute :title, :string
      end
      """

      assert File.read!(path) == module_text(draft_module(opts), expected)

      assert_builds([], path, current, opts)
    end

    @tag :database
    test "writes a draft that finalizes into a versioned migration" do
      opts = opts!("finalizes_written")
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      assert {:ok, draft_path, []} = amend([], nil, current, opts)

      migration = finalize_draft([], current, ~U[2026-08-13 09:15:22.000000Z], opts)

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      module = Module.concat(opts[:namespace], V20260813091522000)
      path = Path.join(opts[:dir], "20260813091522000.ex")

      assert migration.version == "20260813091522000"
      assert migration.module == module

      assert [
               %{op: :create_entity_type, entity_type: MyApp.Task},
               %{op: :add_attribute, entity_type: MyApp.Task, name: :title}
             ] = migration.ops

      refute File.exists?(draft_path)

      expected = """
      create_entity_type MyApp.Task do
        add_attribute :title, :string
      end
      """

      assert File.read!(path) == module_text(module, expected)
    end

    @tag :database
    test "writes a key after the members it names, in a history that builds its index" do
      opts = opts!("writes_key")

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:slug, :string, []}],
            uniques: [{[:slug, :kind], []}]
          }
        })

      assert {:ok, path, []} = amend([], nil, current, opts)

      expected = """
      create_entity_type MyApp.Task do
        add_attribute :kind, :string
        add_attribute :slug, :string
        add_unique [:slug, :kind]
      end
      """

      assert File.read!(path) == module_text(draft_module(opts), expected)

      assert_builds([], path, current, opts)
    end

    @tag :database
    test "finds nothing to do once a key's field is renamed in the history" do
      opts = opts!("key_follows_rename")

      create_body = """
      create_entity_type MyApp.Task do
        add_attribute :kind, :string
        add_attribute :name, :string
        add_unique [:kind, :name]
      end
      """

      rename_body = """
      update_entity_type MyApp.Task do
        rename_attribute :name, :title
      end
      """

      migrations =
        history([{"20260813091521000", create_body}, {"20260813091522000", rename_body}])

      current =
        model(%{
          MyApp.Task => %{
            attributes: [{:kind, :string, []}, {:title, :string, []}],
            uniques: [{[:kind, :title], []}]
          }
        })

      assert amend(migrations, nil, current, opts) == :nothing_to_do
      assert File.ls!(opts[:dir]) == []

      ShadowVerifier.verify!(migrations, current)
    end

    test "names the module after the namespace of the newest migration in the directory" do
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
      migrations = Loader.from_modules!([newest])
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}})

      assert {:ok, path, []} = amend(migrations, nil, current, opts)
      assert File.read!(path) =~ "defmodule #{inspect(draft_module(namespace: namespace))} do"
    end

    test "takes the given namespace while the directory holds no migration" do
      opts = opts!("outside_namespace")

      # Compiled as though in another app's app/migrations/ - an umbrella sibling's.
      migrations = history([{"20260813091521000", "create_entity_type MyApp.Task"}])
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, [optional: true]}]}})

      assert {:ok, path, []} = amend(migrations, nil, current, opts)
      assert File.read!(path) =~ "defmodule #{inspect(draft_module(opts))} do"
    end

    @tag :database
    test "writes a to-one replaced by an attribute taking its column" do
      opts = opts!("takes_column")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Place

           create_entity_type MyApp.Task do
             add_relationship :place, MyApp.Place, optional: true
           end
           """}
        ])

      current =
        model(%{
          MyApp.Place => %{},
          MyApp.Task => %{attributes: [{:place_id, :uuid, [optional: true]}]}
        })

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      answered =
        path
        |> File.read!()
        |> answer_deletes()

      assert answered =~ "add_attribute :place_id, :uuid"
      assert answered =~ "    delete_relationship :place\n"

      File.write!(path, answered)

      assert_builds(migrations, path, current, opts)
    end

    # A backfill applies apart from the ops around it, so the answer can't take the column while
    # the to-one below it still holds it. Each case gives the lines freeing the column and the
    # edits answering the draft.
    fill = "resolve! :fill, attributes: [:place_id]"
    delete = "delete_relationship :place"
    to_many = "update_relationship :place, type: [MyApp.Place]"

    for {label, current_extra, freeing_lines, edits} <- [
          {"a deleted to-one, answered from a value", %{}, [delete],
           [{fill, "add_attribute :place_id, :id, backfill: backup_id"}]},
          {"a deleted to-one, answered from it renamed", %{}, [delete],
           [
             {"#{delete}\n    # RESOLVE",
              "rename_relationship :place, :old_place\n    # RESOLVE"},
             {fill,
              "add_attribute :place_id, :id, backfill: old_place.id\n" <>
                "    delete_relationship :old_place"}
           ]},
          {"a to-one turning to-many, answered from a value",
           %{relationships: [{:place, [MyApp.Place], [optional: true]}]}, [to_many],
           [{fill, "add_attribute :place_id, :id, backfill: backup_id"}]},
          {"a to-one turning to-many, answered from it renamed",
           %{relationships: [{:place, [MyApp.Place], [optional: true]}]}, [to_many],
           [
             {"#{to_many}\n    # RESOLVE",
              "rename_relationship :place, :old_place\n    # RESOLVE"},
             {fill,
              "add_attribute :place_id, :id, backfill: old_place.id\n" <>
                "    update_relationship :old_place, type: [MyApp.Place]\n" <>
                "    rename_relationship :old_place, :place"}
           ]},
          {"a to-one an answer deletes, answered from a value",
           %{relationships: [{:venue, MyApp.Place, [optional: true]}]}, [],
           [
             {"resolve! :relationships, deleted: [:place], added: [:venue]",
              "delete_relationship :place\n" <>
                "    add_relationship :venue, MyApp.Place, optional: true"},
             {fill, "add_attribute :place_id, :id, backfill: backup_id"}
           ]},
          {"a to-one an answer deletes, answered from it renamed",
           %{relationships: [{:venue, MyApp.Place, [optional: true]}]}, [],
           [
             {"resolve! :relationships, deleted: [:place], added: [:venue]",
              "rename_relationship :place, :old_place\n" <>
                "    add_relationship :venue, MyApp.Place, optional: true"},
             {fill,
              "add_attribute :place_id, :id, backfill: old_place.id\n" <>
                "    delete_relationship :old_place"}
           ]}
        ] do
      @tag :database
      test "lets a fill take a column a to-one frees: #{label}" do
        opts = opts!("takes_column_required")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.Place

             create_entity_type MyApp.Task do
               add_relationship :place, MyApp.Place, optional: true
               add_attribute :backup_id, :id, default: "0000000000000000000001"
             end
             """}
          ])

        task =
          Map.merge(
            %{attributes: [], relationships: []},
            unquote(Macro.escape(current_extra)),
            fn _key, left, right -> left ++ right end
          )

        current =
          model(%{
            MyApp.Place => %{},
            MyApp.Task => %{
              task
              | attributes:
                  Enum.sort([
                    {:backup_id, :id, [default: "0000000000000000000001"]},
                    {:place_id, :id, []} | task.attributes
                  ])
            }
          })

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        draft =
          path
          |> File.read!()
          |> answer_deletes()

        for line <- unquote(freeing_lines) do
          assert draft =~ ~r/#{Regex.escape(line)}\n *# RESOLVE: :place_id is required/
          assert draft =~ "#   #{line}\n"
        end

        answered =
          Enum.reduce(unquote(edits), draft, fn {from, to}, text ->
            assert [_before, _after] = String.split(text, from)
            String.replace(text, from, to)
          end)

        File.write!(path, answered)

        assert_builds(migrations, path, current, opts)
      end
    end

    # Only the final model is free of a required cycle, so the swap must not split the file into
    # parts that each have to stand.
    @tag :database
    test "writes that replacement beside a required cycle moving to another side" do
      opts = opts!("takes_column_cycle")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Alpha
           create_entity_type MyApp.Beta
           create_entity_type MyApp.Place

           update_entity_type MyApp.Alpha do
             add_relationship :b, MyApp.Beta, optional: true
           end

           update_entity_type MyApp.Beta do
             add_relationship :a, MyApp.Alpha
             add_relationship :place, MyApp.Place, optional: true
           end
           """}
        ])

      current =
        model(%{
          MyApp.Alpha => %{relationships: [{:b, MyApp.Beta, []}]},
          MyApp.Beta => %{
            attributes: [{:place_id, :uuid, [optional: true]}],
            relationships: [{:a, MyApp.Alpha, [optional: true]}]
          },
          MyApp.Place => %{}
        })

      assert {:ok, path, [_first, _second]} = amend(migrations, nil, current, opts)

      answered =
        path
        |> File.read!()
        |> answer_deletes()
        |> String.replace(
          ~r/^( *)resolve! :fill, attributes: \[:b\]$/m,
          "\\1update_relationship :b, optional: false"
        )

      refute answered =~ ~r/^ *resolve!/m

      File.write!(path, answered)

      assert_builds(migrations, path, current, opts)
    end

    # A backfill applies apart from the ops around it, and a create has to give what its target
    # requires where it stands, so a relaxation is written above the question.
    @tag :database
    test "writes a relaxation above a fill a backfill answers" do
      opts = opts!("backfilled_cycle")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Alpha
           create_entity_type MyApp.Beta
           create_entity_type MyApp.Place

           update_entity_type MyApp.Alpha do
             add_relationship :b, MyApp.Beta, optional: true
           end

           update_entity_type MyApp.Beta do
             add_relationship :a, MyApp.Alpha
             add_relationship :place, MyApp.Place, optional: true
           end
           """}
        ])

      current =
        model(%{
          MyApp.Alpha => %{relationships: [{:b, MyApp.Beta, []}]},
          MyApp.Beta => %{
            attributes: [{:place_id, :uuid, [optional: true]}],
            relationships: [{:a, MyApp.Alpha, [optional: true]}]
          },
          MyApp.Place => %{}
        })

      assert {:ok, path, [_first, _second]} = amend(migrations, nil, current, opts)

      answered =
        path
        |> File.read!()
        |> answer_deletes()
        |> String.replace(
          ~r/^( *)resolve! :fill, attributes: \[:b\]$/m,
          "\\1update_relationship :b, optional: false, backfill: ^\"02wndAAHBC95f4Al8rNFlA\""
        )

      refute answered =~ ~r/^ *resolve!/m

      File.write!(path, answered)

      assert_builds(migrations, path, current, opts)
    end

    # The blocks asking for a fill are written by name, so a relaxation in a later one is written
    # above all of them - with the other changes it makes to the member, too.
    for {label, dir, changes, text} <- [
          {"alone", "backfilled_cross_block_cycle", [optional: true], "optional: true"},
          {"beside another change", "backfilled_cross_block_cycle_unique",
           [optional: true, unique: true], "optional: true, unique: true"}
        ] do
      @tag :database
      test "writes a relaxation #{label} above another block's fill a backfill answers" do
        opts = opts!(unquote(dir))

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.Alpha
             create_entity_type MyApp.Beta
             create_entity_type MyApp.Place

             update_entity_type MyApp.Alpha do
               add_relationship :b, MyApp.Beta, optional: true
             end

             update_entity_type MyApp.Beta do
               add_relationship :a, MyApp.Alpha
               add_relationship :place, MyApp.Place, optional: true
             end
             """}
          ])

        current =
          model(%{
            MyApp.Alpha => %{relationships: [{:b, MyApp.Beta, []}]},
            MyApp.Beta => %{
              relationships: [{:a, MyApp.Alpha, unquote(changes)}, {:place, MyApp.Place, []}]
            },
            MyApp.Place => %{}
          })

        assert {:ok, path, [_first, _second]} = amend(migrations, nil, current, opts)

        assert File.read!(path) =~
                 ~r/update_entity_type MyApp.Beta do\n    # Tabs .*\n    # To .*\n    # .*\n    update_relationship :a, #{unquote(text)}\n  end\n\n  update_entity_type MyApp.Alpha do/

        answered =
          path
          |> File.read!()
          |> String.replace(
            ~r/^( *)resolve! :fill, attributes: \[:(b|place)\]$/m,
            "\\1update_relationship :\\2, optional: false, backfill: ^\"02wndAAHBC95f4Al8rNFlA\""
          )

        refute answered =~ ~r/^ *resolve!/m

        File.write!(path, answered)

        assert_builds(migrations, path, current, opts)
      end
    end

    # A delete stays in its fill block, since the block's own backfill can read what it takes away.
    # The cycle it ends is there while the fill above it runs, and the file applies all the same.
    @tag :database
    test "applies a delete ending a required cycle written below another block's fill a backfill answers" do
      opts = opts!("backfilled_cross_block_cycle_delete")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Alpha
           create_entity_type MyApp.Beta
           create_entity_type MyApp.Place

           update_entity_type MyApp.Alpha do
             add_relationship :b, MyApp.Beta, optional: true
           end

           update_entity_type MyApp.Beta do
             add_relationship :a, MyApp.Alpha
             add_relationship :place, MyApp.Place, optional: true
           end
           """}
        ])

      current =
        model(%{
          MyApp.Alpha => %{relationships: [{:b, MyApp.Beta, []}]},
          MyApp.Beta => %{relationships: [{:place, MyApp.Place, []}]},
          MyApp.Place => %{}
        })

      assert {:ok, path, [_first, _second, _third]} = amend(migrations, nil, current, opts)

      written =
        path
        |> File.read!()
        |> answer_deletes()

      assert written =~
               ~r/update_entity_type MyApp.Alpha do.*update_entity_type MyApp.Beta do.*\n    delete_relationship :a\n/s

      answered =
        String.replace(
          written,
          ~r/^( *)resolve! :fill, attributes: \[:(b|place)\]$/m,
          "\\1update_relationship :\\2, optional: false, backfill: ^\"02wndAAHBC95f4Al8rNFlA\""
        )

      refute answered =~ ~r/^ *resolve!/m

      File.write!(path, answered)

      assert_builds(migrations, path, current, opts)
    end

    # The blocks asking for a fill come after the others, so a retarget in another block can close
    # a cycle a delete in the first of them ends. The file applies with the cycle there in between.
    @tag :database
    test "applies a delete ending a required cycle written below a retarget closing it" do
      opts = opts!("retargeted_cycle_delete")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Alpha
           create_entity_type MyApp.Gamma
           create_entity_type MyApp.Other

           update_entity_type MyApp.Alpha do
             add_attribute :title, :string, optional: true
             add_relationship :e, MyApp.Gamma
           end

           update_entity_type MyApp.Gamma do
             add_relationship :g, MyApp.Other
           end
           """}
        ])

      current =
        model(%{
          MyApp.Alpha => %{attributes: [{:title, :string, []}]},
          MyApp.Gamma => %{relationships: [{:g, MyApp.Alpha, []}]},
          MyApp.Other => %{}
        })

      assert {:ok, path, [_first, _second]} = amend(migrations, nil, current, opts)

      written =
        path
        |> File.read!()
        |> answer_deletes()
        |> drop_kept_id_notes()

      assert written =~
               "update_entity_type MyApp.Gamma do\n    update_relationship :g, type: MyApp.Alpha\n  end"

      assert written =~
               ~r/update_entity_type MyApp.Gamma do.*update_entity_type MyApp.Alpha do.*\n    delete_relationship :e\n/s

      answered =
        String.replace(
          written,
          ~r/^( *)resolve! :fill, attributes: \[:title\]$/m,
          "\\1update_attribute :title, optional: false, backfill: \"untitled\""
        )

      refute answered =~ ~r/^ *resolve!/m

      File.write!(path, answered)

      assert_builds(migrations, path, current, opts)
    end

    # The relaxation goes right below the creations, so above the blocks asking no fill too.
    @tag :database
    test "writes a relaxation from a fill block above a block asking no fill" do
      opts = opts!("retargeted_cycle_relaxation")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Zeta
           create_entity_type MyApp.Gamma
           create_entity_type MyApp.Other

           update_entity_type MyApp.Zeta do
             add_attribute :title, :string, optional: true
             add_relationship :e, MyApp.Gamma
           end

           update_entity_type MyApp.Gamma do
             add_relationship :g, MyApp.Other
           end
           """}
        ])

      current =
        model(%{
          MyApp.Zeta => %{
            attributes: [{:title, :string, []}],
            relationships: [{:e, MyApp.Gamma, [optional: true]}]
          },
          MyApp.Gamma => %{relationships: [{:g, MyApp.Zeta, []}]},
          MyApp.Other => %{}
        })

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      written =
        path
        |> File.read!()
        |> drop_kept_id_notes()

      assert written =~
               "    update_relationship :e, optional: true\n" <>
                 "  end\n\n" <>
                 "  update_entity_type MyApp.Gamma do\n" <>
                 "    update_relationship :g, type: MyApp.Zeta\n" <>
                 "  end\n"

      answered =
        String.replace(
          written,
          ~r/^( *)resolve! :fill, attributes: \[:title\]$/m,
          "\\1update_attribute :title, optional: false, backfill: \"untitled\""
        )

      refute answered =~ ~r/^ *resolve!/m

      File.write!(path, answered)

      assert_builds(migrations, path, current, opts)
    end

    # Each case gives the history and model entries, lines the draft holds, and the edits answering
    # it. The first one starts from an extract, whose values deleting the resolve! line drops.
    trip_fields = [{:city, :string, [optional: true]}, {:street, :string, []}]
    link = {:address, MyApp.Address, [optional: true]}
    move = "resolve! :move, attributes: [:city, :street], to: MyApp.Address\n"
    line = "add_relationship :address, MyApp.Address, optional: true"

    create_trip = """
    create_entity_type MyApp.Trip do
      add_attribute :city, :string, optional: true
      add_attribute :street, :string
    end
    """

    create_address = """
    create_entity_type MyApp.Address do
      add_attribute :city, :string, optional: true
      add_attribute :street, :string
    end
    """

    link_trip = """
    create_entity_type MyApp.Trip do
      add_relationship :address, MyApp.Address, optional: true
    end
    """

    merged_street =
      {"resolve! :fill, attributes: [:street]",
       "add_attribute :street, :string, optional: true, backfill: address.street"}

    extracted = %{
      MyApp.Address => %{attributes: trip_fields},
      MyApp.Trip => %{relationships: [link]}
    }

    # Trip and Zone each move values to the other, so one of the creates stands above the block of
    # its target.
    create_city_trip = """
    create_entity_type MyApp.Trip do
      add_attribute :city, :string
    end
    """

    zone_trip = %{
      attributes: [{:m, :string, [optional: true]}],
      relationships: [{:zone, MyApp.Zone, [optional: true]}]
    }

    both_ways = [
      {"resolve! :attributes, deleted: [:city], added: [:m]",
       "add_attribute :m, :string, optional: true"},
      {"resolve! :move, attributes: [:city], to: MyApp.Zone\n", ""},
      {"    add_relationship :zone, MyApp.Zone, optional: true\n",
       "    add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: city)\n" <>
         "    delete_attribute :city\n"},
      {"resolve! :move, attributes: [:m], to: MyApp.Trip\n", ""},
      {"    add_relationship :trip, MyApp.Trip, optional: true\n",
       "    add_relationship :trip, MyApp.Trip, optional: true, " <>
         "backfill: create(m: m)\n"}
    ]

    # Carrier creates rows of Zone, Trip creates rows of Carrier and reads Zone, so Zone's block, which
    # asks nothing, stands below the create of its rows.
    # Normalized, as cases below replace whole lines of it.
    create_ring =
      normalize_newlines("""
      create_entity_type MyApp.Order

      create_entity_type MyApp.Carrier do
        add_attribute :city, :string
        add_attribute :n, :string
      end

      create_entity_type MyApp.Zone do
        add_attribute :city, :string
        add_attribute :code, :string
        add_relationship :boss, MyApp.Order
      end

      create_entity_type MyApp.Trip do
        add_attribute :n, :string
        add_relationship :place, MyApp.Zone
      end
      """)

    zone_fields = [{:city, :string, []}, {:code, :string, []}]

    ring = %{
      MyApp.Carrier => %{
        attributes: [{:n, :string, []}],
        relationships: [{:zone, MyApp.Zone, [optional: true]}]
      },
      MyApp.Order => %{},
      MyApp.Trip => %{
        attributes: [{:code, :string, [optional: true]}],
        relationships: [{:carrier, MyApp.Carrier, [optional: true]}]
      }
    }

    ring_edits = [
      {"resolve! :move, attributes: [:city], to: MyApp.Zone\n", ""},
      {"    add_relationship :zone, MyApp.Zone, optional: true\n",
       "    add_relationship :zone, MyApp.Zone, optional: true, " <>
         "backfill: create(city: city, code: \"none\")\n"},
      {"resolve! :attributes, deleted: [:n], added: [:code]",
       "add_attribute :code, :string, optional: true, backfill: place.code"},
      {"resolve! :relationships, deleted: [:place], added: [:carrier]",
       "add_relationship :carrier, MyApp.Carrier, optional: true, backfill: create(n: n)\n" <>
         "    delete_relationship :place\n    delete_attribute :n"}
    ]

    # Zone's to-one turns to Carrier, so the create of its rows links them back.
    linked_ring_edits =
      Enum.map(ring_edits, fn {from, to} ->
        {from, String.replace(to, "code: \"none\")", "code: \"none\", boss_id: id)")}
      end)

    create_named_ring =
      String.replace(
        create_ring,
        "create_entity_type MyApp.Order\n",
        "create_entity_type MyApp.Order do\n  add_attribute :name, :string\nend\n"
      )

    # Trip's create stands above the block of Zone, which both ways or in the ring has to stay below
    # it, so what it leaves out of Zone is lifted above it.
    both_ways_zone = fn member ->
      """
      create_entity_type MyApp.Depot

      create_entity_type MyApp.Order

      create_entity_type MyApp.Zone do
        add_attribute :city, :string
        add_attribute :m, :string, optional: true
        #{member}
      end
      """
    end

    both_ways_current = fn attributes, relationships ->
      %{
        MyApp.Depot => %{},
        MyApp.Order => %{},
        MyApp.Trip => zone_trip,
        MyApp.Zone => %{
          attributes: attributes,
          relationships: [{:trip, MyApp.Trip, [optional: true]} | relationships]
        }
      }
    end

    city = {:city, :string, []}

    # Zone's block above the create, with the line lifting the given member, up to the next block.
    lifted = fn verb, name, next_type ->
      reason =
        if verb == "update_attribute",
          do: "attribute #{name}, so the attribute\n    # can't be required above it.\n",
          else: "to-one #{name}, so the to-one can't be\n    # required above it.\n"

      "  update_entity_type MyApp.Zone do\n" <>
        "    # The create(...) suggested below gives no value for the #{reason}" <>
        "    #{verb} #{name}, optional: true\n  end\n\n" <>
        "  update_entity_type #{next_type} do\n"
    end

    lifted_kind = lifted.("update_attribute", ":kind", "MyApp.Trip")
    lifted_boss = lifted.("update_relationship", ":boss", "MyApp.Trip")

    lifted_cases =
      for {label, dir, member, attributes, relationships, draft_lines} <- [
            {"losing an attribute, with a default for one the create gives", "delete",
             "add_attribute :kind, :string", [{:city, :string, [default: "none"]}], [],
             [
               lifted_kind,
               "    update_attribute :city, default: \"none\"\n    delete_attribute :kind\n" <>
                 "    delete_attribute :m\n  end\nend\n"
             ]},
            {"giving attributes a default", "default",
             "add_attribute :kind, :string\n  add_attribute :state, :enum, values: [:a]",
             [
               city,
               {:kind, :string, [default: "none"]},
               {:state, :enum, [default: :a, values: [:a]]}
             ], [],
             [
               "\n  update_entity_type MyApp.Zone do\n    update_attribute :kind, default: \"none\"\n" <>
                 "    update_attribute :state, default: :a\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n",
               "    add_relationship :trip, MyApp.Trip, optional: true\n    delete_attribute :m\n  end\nend\n"
             ]},
            {"turning an attribute optional with a new value rule", "rule_optional",
             "add_attribute :kind, :string",
             [city, {:kind, :string, [max_length: 9, optional: true]}], [],
             [
               """
                 update_entity_type MyApp.Zone do
                   # The create(...) suggested below gives no value for the attribute :kind, so the attribute
                   # can't be required above it.
                   # Tabs opened before the deploy expect a value in :kind, so rows with none are missing there.
                   # To show one there, give update_attribute old_clients_get: <value or expression> before the
                   # migration is applied.
                   update_attribute :kind, optional: true
                 end

                 update_entity_type MyApp.Trip do
               """,
               "    update_attribute :kind, max_length: 9\n    delete_attribute :m\n  end\nend\n"
             ]},
            {"giving an attribute a default and a new value rule", "rule_default",
             "add_attribute :kind, :string",
             [city, {:kind, :string, [default: "none", max_length: 9]}], [],
             [
               lifted_kind,
               "    update_attribute :kind, default: \"none\", max_length: 9, optional: false\n" <>
                 "    delete_attribute :m\n  end\nend\n"
             ]},
            {"turning an attribute optional with a new type", "retype_optional",
             "add_attribute :kind, :integer", [city, {:kind, :float, [optional: true]}], [],
             [
               lifted_kind,
               "    update_attribute :kind, type: :float\n    delete_attribute :m\n  end\nend\n"
             ]},
            {"giving an attribute a new type and a default", "retype_default",
             "add_attribute :kind, :integer", [city, {:kind, :float, [default: 1.5]}], [],
             [
               lifted_kind,
               "    update_attribute :kind, default: 1.5, type: :float\n" <>
                 "    update_attribute :kind, optional: false, backfill: 1.5\n" <>
                 "    delete_attribute :m\n  end\nend\n"
             ]},
            {"giving an attribute a new type and a default written pinned", "retype_date",
             "add_attribute :kind, :datetime", [city, {:kind, :date, [default: ~D[2026-08-13]]}],
             [],
             [
               lifted_kind,
               "    update_attribute :kind, default: ~D[2026-08-13], type: :date\n" <>
                 "    update_attribute :kind, optional: false, backfill: ^~D[2026-08-13]\n"
             ]},
            {"giving an enum a default added in the same file", "enum_default",
             "add_attribute :kind, :enum, values: [:a]",
             [city, {:kind, :enum, [default: :b, values: [:a, :b]]}], [],
             [
               lifted_kind,
               "    add_relationship :trip, MyApp.Trip, optional: true\n" <>
                 "    update_attribute :kind, default: :b, optional: false\n    delete_attribute :m\n"
             ]},
            {"turning a to-one into a to-many", "widen", "add_relationship :boss, MyApp.Order",
             [city], [{:boss, [MyApp.Order], []}],
             [
               lifted_boss,
               "    update_relationship :boss, optional: false, type: [MyApp.Order]\n  end\nend\n"
             ]},
            {"turning a to-one optional with a new target", "retarget",
             "add_relationship :boss, MyApp.Order", [city],
             [{:boss, MyApp.Depot, [optional: true]}],
             [lifted_boss, "    update_relationship :boss, type: MyApp.Depot\n  end\nend\n"]},
            {"losing an attribute in a unique key", "delete_key",
             "add_attribute :kind, :string\n  add_unique [:city, :kind]", [city], [],
             [
               "  update_entity_type MyApp.Zone do\n    delete_unique [:city, :kind]\n\n" <>
                 "    # The create(...) suggested below gives no value for the attribute :kind, so the " <>
                 "attribute\n    # can't be required above it.\n" <>
                 "    update_attribute :kind, optional: true\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n",
               "    delete_attribute :kind\n    delete_attribute :m\n  end\nend\n"
             ]},
            {"dropping a unique key of attributes that stay", "drop_key",
             "add_attribute :state, :string, optional: true\n  add_unique [:city, :state]",
             [city, {:state, :string, [optional: true]}], [],
             [
               "  update_entity_type MyApp.Zone do\n    delete_unique [:city, :state]\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n"
             ]}
          ] do
        {"an extract into a target #{label}, with one the other way", "extract_lifted_#{dir}",
         [create_city_trip, both_ways_zone.(member)],
         both_ways_current.(attributes, relationships), draft_lines, both_ways}
      end

    # Trip's create stands above the block where Zone gets its to-one to Trip, so it's suggested without
    # the link back. So is Zone's, below, as the rows of Zone made above hold no :m.
    suggested_create_zone =
      "    #   add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: city)  - each\n"

    unlinked_zone =
      "    # It leaves out :trip of MyApp.Zone, which points to MyApp.Trip only below it.\n"

    unlinked_draft_lines = [
      suggested_create_zone,
      unlinked_zone,
      "    #   add_relationship :trip, MyApp.Trip, optional: true, backfill: create(m: m)  - each row\n",
      "    # The create leaves out :zone of MyApp.Trip, as with it each MyApp.Zone made above, which\n" <>
        "    # holds none of the values, would need an empty MyApp.Trip. The rows it makes have no :zone,\n" <>
        "    # but :trip of the MyApp.Zone they're made from points at them.\n"
    ]

    unlinked_cases =
      for {label, dir, member} <- [
            {"only added in the same file", "added", ""},
            {"taking over the name of an attribute", "name", "add_attribute :trip, :string"},
            {"taking over the column of an attribute", "column",
             "add_attribute :trip_id, :string"}
          ] do
        {"an extract into a target with a link back #{label}, with one the other way",
         "extract_unlinked_#{dir}", [create_city_trip, both_ways_zone.(member)],
         both_ways_current.([city], []), unlinked_draft_lines, both_ways}
      end

    # Every row of Zone needs a row of Trip here, those Trip's create makes above included.
    unlinked_required_case =
      {"an extract into a target with a required link back only added in the same file, with one the other way",
       "extract_unlinked_required", [create_city_trip, both_ways_zone.("")],
       put_in(both_ways_current.([city], []), [MyApp.Zone, :relationships], [
         {:trip, MyApp.Trip, []}
       ]), [suggested_create_zone, unlinked_zone],
       [
         {"resolve! :fill, attributes: [:trip]",
          "add_relationship :trip, MyApp.Trip, backfill: create(m: m, zone_id: id)"}
         | Enum.take(both_ways, 3)
       ]}

    # Trip gives Zone's :city a value of the type it only gets in this file.
    gives_new_type =
      "    # The create(...) suggested below needs :city to have its new type, so the type changes above\n" <>
        "    # it.\n"

    lifted_type_cases =
      for {label, dir, trip_city, zone_city, city, draft_lines} <- [
            {"changing the type of an attribute", "type", ":string", ":integer",
             {:city, :string, []},
             [
               suggested_create_zone,
               "\n  update_entity_type MyApp.Zone do\n",
               "    update_attribute :city, type: :string\n  end\n\n  update_entity_type MyApp.Trip do\n"
             ]},
            {"changing the type of an attribute with a new value rule", "type_rule", ":string",
             ":integer", {:city, :string, [max_length: 9]},
             [
               gives_new_type,
               "    update_attribute :city, type: :string\n  end\n\n  update_entity_type MyApp.Trip do\n",
               "    update_attribute :city, max_length: 9\n    delete_attribute :m\n  end\nend\n"
             ]},
            {"changing the type of an attribute with a value rule", "type_old_rule", ":integer",
             ":string, max_length: 5", {:city, :integer, []},
             [
               "    update_attribute :city, max_length: nil, type: :integer\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n"
             ]},
            {"changing the type and the value rule of an attribute", "type_changed_rule",
             ":float", ":integer, min: 1", {:city, :float, [min: 1.5]},
             [
               gives_new_type,
               "    update_attribute :city, min: nil, type: :float\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n",
               "    update_attribute :city, min: 1.5\n    delete_attribute :m\n  end\nend\n"
             ]},
            {"turning an attribute into a string that can be empty", "type_empty", ":string",
             ":integer", {:city, :string, [default: "", max_length: 9, min_length: 0]},
             [
               gives_new_type,
               "    update_attribute :city, default: \"\", min_length: 0, type: :string\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n",
               "    update_attribute :city, max_length: 9\n    delete_attribute :m\n  end\nend\n"
             ]},
            {"turning an attribute into a string that is always empty", "type_always_empty",
             ":string", ":integer", {:city, :string, [default: "", length: 0]},
             [
               "    update_attribute :city, default: \"\", length: 0, type: :string\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n"
             ]},
            {"turning an enum into a string", "type_from_enum", ":string", ":enum, values: [:a]",
             {:city, :string, []},
             [
               "    update_attribute :city, type: :string\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n"
             ]}
          ] do
        {"an extract into a target #{label} it gives, with one the other way",
         "extract_lifted_#{dir}",
         [
           String.replace(create_city_trip, ":string", trip_city),
           ""
           |> both_ways_zone.()
           |> String.replace("add_attribute :city, :string", "add_attribute :city, #{zone_city}")
         ], both_ways_current.([city], []), draft_lines, both_ways}
      end

    # Trip gives Zone's :city a value its enum only gains in this file.
    gives_new_values =
      "    # The create(...) suggested below can give :city values it doesn't have yet, so they're added\n" <>
        "    # above it.\n"

    lifted_value_cases =
      for {label, dir, values, draft_lines} <- [
            {"a value", "value", [:a, :b],
             [
               gives_new_values,
               "    add_enum_value :city, :b, after: :a\n  end\n\n  update_entity_type MyApp.Trip do\n"
             ]},
            {"values around the one it has", "values", [:c, :d, :a, :b],
             [
               gives_new_values,
               "    add_enum_value :city, :c, before: :a\n    add_enum_value :city, :d, after: :c\n" <>
                 "    add_enum_value :city, :b, after: :a\n  end\n\n" <>
                 "  update_entity_type MyApp.Trip do\n"
             ]}
          ] do
        {"an extract into a target whose enum gains #{label}, with one the other way",
         "extract_lifted_enum_#{dir}",
         [
           String.replace(create_city_trip, ":string", ":enum, values: [:a, :b]"),
           ""
           |> both_ways_zone.()
           |> String.replace(
             "add_attribute :city, :string",
             "add_attribute :city, :enum, values: [:a]"
           )
         ], both_ways_current.([{:city, :enum, [values: values]}], []), draft_lines, both_ways}
      end

    # Carrier and Trip both make rows of Zone, and Zone rows of both, so Zone's block stands below
    # both creates. Only Trip gives :city.
    lifted_two_creates_case =
      {"an extract into a target changing the type of an attribute another create leaves out",
       "extract_lifted_type_left_out",
       [
         create_city_trip,
         """
         create_entity_type MyApp.Carrier do
           add_attribute :code, :string
         end

         create_entity_type MyApp.Zone do
           add_attribute :city, :integer
           add_attribute :code, :string, optional: true
           add_attribute :m, :string, optional: true
           add_attribute :n, :string, optional: true
         end
         """
       ],
       %{
         MyApp.Carrier => %{
           attributes: [{:n, :string, [optional: true]}],
           relationships: [{:zone, MyApp.Zone, [optional: true]}]
         },
         MyApp.Trip => zone_trip,
         MyApp.Zone => %{
           attributes: [
             {:city, :string, [max_length: 9, optional: true]},
             {:code, :string, [optional: true]}
           ],
           relationships: [
             {:carrier, MyApp.Carrier, [optional: true]},
             {:trip, MyApp.Trip, [optional: true]}
           ]
         }
       },
       [
         gives_new_type,
         "    update_attribute :city, optional: true, type: :string\n  end\n\n" <>
           "  update_entity_type MyApp.Carrier do\n",
         "    update_attribute :city, max_length: 9\n"
       ],
       [
         {"resolve! :attributes, deleted: [:code], added: [:n]",
          "add_attribute :n, :string, optional: true"},
         {"resolve! :move, attributes: [:code], to: MyApp.Zone\n", ""},
         {"    add_relationship :zone, MyApp.Zone, optional: true\n  end\n\n" <>
            "  update_entity_type MyApp.Trip do\n",
          "    add_relationship :zone, MyApp.Zone, optional: true, backfill: create(code: code)\n" <>
            "    delete_attribute :code\n  end\n\n  update_entity_type MyApp.Trip do\n"},
         {"resolve! :move, attributes: [:n], to: MyApp.Carrier\n", ""}
         | both_ways
       ]}

    # Trip gives Zone's :boss the row it's made from, which it only points to in this file.
    gives_new_target = fn source ->
      "    # The create(...) suggested below needs :boss to point to #{source}, so its target changes\n" <>
        "    # above it.\n"
    end

    both_ways_linked =
      Enum.map(both_ways, fn {from, to} ->
        {from, String.replace(to, "create(city: city)", "create(city: city, boss_id: id)")}
      end)

    lifted_retarget_cases =
      for {label, dir, old_opts, opts, changes} <- [
            {"that stays required", "required", "", [], "type: MyApp.Trip"},
            {"that was optional already", "optional", ", optional: true", [optional: true],
             "type: MyApp.Trip"},
            {"that turns optional", "relaxed", "", [optional: true],
             "optional: true, type: MyApp.Trip"}
          ] do
        {"an extract into a target pointing a to-one #{label} back at the source, with one the other way",
         "extract_lifted_retarget_#{dir}",
         [create_city_trip, both_ways_zone.("add_relationship :boss, MyApp.Order#{old_opts}")],
         both_ways_current.([city], [{:boss, MyApp.Trip, opts}]),
         [
           "  update_entity_type MyApp.Zone do\n" <>
             gives_new_target.("MyApp.Trip") <>
             "    update_relationship :boss, #{changes}\n  end\n\n" <>
             "  update_entity_type MyApp.Trip do\n"
         ], both_ways_linked}
      end

    # The create doesn't give Zone's member, which the developer adds with what the file changes it to.
    lifted_added_cases =
      for {label, dir, member, attributes, relationships, reason, line, given} <- [
            {"changing the type of an attribute", "type", "add_attribute :kind, :string",
             [{:kind, :integer, [min: 1]}], [],
             "needs :kind to have its new type, so the type changes above\n    # it.\n",
             "update_attribute :kind, type: :integer", "kind: 7"},
            {"whose enum gains a value", "value", "add_attribute :kind, :enum, values: [:a]",
             [{:kind, :enum, [values: [:a, :b]]}], [],
             "can give :kind values it doesn't have yet, so they're added\n    # above it.\n",
             "add_enum_value :kind, :b, after: :a", "kind: :b"},
            {"changing the target of a to-one", "target", "add_relationship :boss, MyApp.Order",
             [], [{:boss, MyApp.Depot, []}],
             "needs :boss to point to MyApp.Depot, so its target changes\n    # above it.\n",
             "update_relationship :boss, type: MyApp.Depot",
             "boss_id: \"0000000000000000000001\""}
          ] do
        {"an extract into a target #{label} the developer adds to its create",
         "extract_lifted_added_#{dir}", [create_city_trip, both_ways_zone.(member)],
         both_ways_current.([city | attributes], relationships),
         [
           "  update_entity_type MyApp.Zone do\n" <>
             "    # The create(...) suggested below " <> reason,
           "    #{line}\n  end\n\n  update_entity_type MyApp.Trip do\n"
         ],
         Enum.map(both_ways, fn {from, to} ->
           {from, String.replace(to, "create(city: city)", "create(city: city, #{given})")}
         end)}
      end

    # Neither type gains a to-one, so both creates stand on temporary ones.
    lifted_retarget_each_other_case =
      {"extracts of two types whose to-ones are pointed at each other",
       "extract_lifted_retarget_each_other",
       [
         """
         create_entity_type MyApp.Order

         create_entity_type MyApp.Trip do
           add_attribute :city, :string
           add_attribute :m, :string, optional: true
           add_relationship :place, MyApp.Order, optional: true
         end

         create_entity_type MyApp.Zone do
           add_attribute :city, :string
           add_attribute :m, :string, optional: true
           add_relationship :boss, MyApp.Order
         end
         """
       ],
       %{
         MyApp.Order => %{},
         MyApp.Trip => %{
           attributes: [{:m, :string, [optional: true]}],
           relationships: [{:place, MyApp.Zone, [optional: true]}]
         },
         MyApp.Zone => %{
           attributes: [city],
           relationships: [{:boss, MyApp.Trip, []}]
         }
       },
       [
         "  update_entity_type MyApp.Zone do\n" <>
           gives_new_target.("MyApp.Trip") <>
           "    update_relationship :boss, type: MyApp.Trip\n  end\n\n" <>
           "  update_entity_type MyApp.Trip do\n",
         "    #       id)  - each row, those made above included, gets a MyApp.Trip of its own, with what it\n"
       ],
       [
         {"resolve! :move, attributes: [:city], to: MyApp.Zone\n",
          "add_relationship :tmp_zone, MyApp.Zone, optional: true, " <>
            "backfill: create(city: city, boss_id: id)\n" <>
            "    delete_relationship :tmp_zone\n"},
         {"resolve! :move, attributes: [:m], to: MyApp.Trip\n",
          "add_relationship :tmp_trip, MyApp.Trip, optional: true, " <>
            "backfill: create(m: m, place_id: id)\n" <>
            "    delete_relationship :tmp_trip\n"}
       ]}

    # The source gains no to-one, so its create stands on a temporary one, and its target only gets the
    # to-one it gives in its own block, which comes above whatever the types are called.
    temporary_link_cases =
      for {source, target, target_name, label} <- [
            {MyApp.Trip, MyApp.Zone, "zone", "sorting after it"},
            {MyApp.Zone, MyApp.Trip, "trip", "sorting before it"}
          ] do
        temporary = "tmp_#{target_name}"

        {"an extract through a temporary to-one into a target #{label}, with one the other way",
         "extract_temporary_to_#{target_name}",
         [
           """
           create_entity_type #{inspect(source)} do
             add_attribute :city, :string
             add_attribute :m, :string, optional: true
           end

           create_entity_type #{inspect(target)} do
             add_attribute :city, :string, optional: true
             add_attribute :m, :string, optional: true
           end
           """
         ],
         %{
           source => %{attributes: [{:m, :string, [optional: true]}]},
           target => %{
             attributes: [{:city, :string, [optional: true]}],
             relationships: [{:back, source, [optional: true]}]
           }
         },
         [
           "    add_relationship :back, #{inspect(source)}, optional: true\n" <>
             "    delete_attribute :m\n  end\n\n" <>
             "  update_entity_type #{inspect(source)} do\n"
         ],
         [
           {"resolve! :move, attributes: [:m], to: #{inspect(source)}\n", ""},
           {"    add_relationship :back, #{inspect(source)}, optional: true\n",
            "    add_relationship :back, #{inspect(source)}, optional: true, " <>
              "backfill: create(m: m)\n"},
           {"resolve! :move, attributes: [:city], to: #{inspect(target)}\n",
            "add_relationship :#{temporary}, #{inspect(target)}, optional: true, " <>
              "backfill: create(city: city, back_id: id)\n" <>
              "    delete_relationship :#{temporary}\n"}
         ]}
      end

    # Zone's :boss only points to Trip once the fill question is answered, so it can't go above.
    temporary_withheld_case =
      {"an extract through a temporary to-one into a target whose to-one turns required pointing back at the source, with one the other way",
       "extract_temporary_withheld",
       [
         """
         create_entity_type MyApp.Order

         create_entity_type MyApp.Trip do
           add_attribute :city, :string
           add_attribute :m, :string, optional: true
         end

         create_entity_type MyApp.Zone do
           add_attribute :city, :string, optional: true
           add_attribute :m, :string, optional: true
           add_relationship :boss, MyApp.Order, optional: true
         end
         """
       ],
       %{
         MyApp.Order => %{},
         MyApp.Trip => %{attributes: [{:m, :string, [optional: true]}]},
         MyApp.Zone => %{
           attributes: [{:city, :string, [optional: true]}],
           relationships: [{:boss, MyApp.Trip, []}]
         }
       }, [],
       [
         {"resolve! :fill, attributes: [:boss]",
          "update_relationship :boss, type: MyApp.Trip\n" <>
            "    update_relationship :boss, optional: false, backfill: create(m: m)"},
         {"resolve! :move, attributes: [:city], to: MyApp.Zone\n",
          "add_relationship :tmp_zone, MyApp.Zone, optional: true, " <>
            "backfill: create(city: city, boss_id: id)\n" <>
            "    delete_relationship :tmp_zone\n"}
       ]}

    # Zone's :boss goes above Trip's create, and Trip's path reads the :n Zone loses, so Trip's block
    # stays above Zone's.
    temporary_read_case =
      {"an extract through a temporary to-one into a target a merge reads",
       "extract_temporary_read",
       [
         """
         create_entity_type MyApp.Order

         create_entity_type MyApp.Zone do
           add_attribute :n, :string
           add_attribute :p, :string, optional: true
           add_relationship :boss, MyApp.Order
         end

         create_entity_type MyApp.Trip do
           add_attribute :p, :string
           add_relationship :zone, MyApp.Zone, optional: true
         end
         """
       ],
       %{
         MyApp.Order => %{},
         MyApp.Trip => %{attributes: [{:n, :string, [optional: true]}]},
         MyApp.Zone => %{
           attributes: [{:p, :string, [optional: true]}],
           relationships: [{:boss, MyApp.Trip, [optional: true]}]
         }
       }, ["  update_entity_type MyApp.Zone do\n    delete_attribute :n\n  end\nend\n"],
       [
         {"resolve! :attributes, deleted: [:p], added: [:n]",
          "add_attribute :n, :string, optional: true, backfill: zone.n"},
         {"resolve! :move, attributes: [:p], to: MyApp.Zone\n",
          "add_relationship :tmp_zone, MyApp.Zone, optional: true, " <>
            "backfill: create(p: p, boss_id: id)\n" <>
            "    delete_relationship :tmp_zone\n    delete_attribute :p\n"}
       ]}

    # Trip's create needs Zone's :carrier, which the developer adds to it, so Zone's block goes above
    # Trip's, which goes above Carrier's for the :trip Carrier's create gives.
    temporary_added_case =
      {"an extract through a temporary to-one into a target whose create needs a to-one added to it",
       "extract_temporary_added",
       [
         """
         create_entity_type MyApp.Carrier do
           add_attribute :q, :string
           add_attribute :w, :string, optional: true
         end

         create_entity_type MyApp.Trip do
           add_attribute :q, :string
           add_attribute :v, :string
         end

         create_entity_type MyApp.Zone do
           add_attribute :v, :string
           add_attribute :w, :string, optional: true
           add_relationship :r, MyApp.Carrier, optional: true
         end
         """
       ],
       %{
         MyApp.Carrier => %{attributes: [{:w, :string, [optional: true]}]},
         MyApp.Trip => %{
           attributes: [{:q, :string, []}],
           relationships: [{:s, MyApp.Carrier, [optional: true]}]
         },
         MyApp.Zone => %{
           attributes: [{:v, :string, []}],
           relationships: [{:carrier, MyApp.Carrier, []}, {:r, MyApp.Trip, [optional: true]}]
         }
       }, [],
       [
         {"resolve! :fill, attributes: [:carrier]\n",
          "add_relationship :carrier, MyApp.Carrier, backfill: create(w: w)\n"},
         {"resolve! :move, attributes: [:v], to: MyApp.Zone\n",
          "add_relationship :tmp_zone, MyApp.Zone, optional: true, " <>
            "backfill: create(v: v, r_id: id, carrier_id: \"0000000000000000000001\")\n" <>
            "    delete_relationship :tmp_zone\n"},
         {"resolve! :move, attributes: [:q], to: MyApp.Trip\n",
          "add_relationship :tmp_trip, MyApp.Trip, optional: true, " <>
            "backfill: create(q: coalesce(q, \"none\"), s_id: id)\n" <>
            "    delete_relationship :tmp_trip\n"}
       ]}

    # Trip gives Zone's members values that can be nil, beside one that makes the row anyway.
    lifted_nil_cases = [
      {"an extract giving nils to attributes its target turns optional, with one the other way",
       "extract_lifted_nil",
       [
         """
         create_entity_type MyApp.Trip do
           add_attribute :city, :string, optional: true
           add_attribute :code, :string, optional: true
           add_attribute :kind, :enum, optional: true, values: [:a]
           add_attribute :street, :string
         end
         """,
         both_ways_zone.("""
         add_attribute :code, :string, default: "none"
         add_attribute :kind, :enum, values: [:a]
         add_attribute :street, :string
         """)
       ],
       both_ways_current.(
         [
           {:city, :string, [max_length: 9, optional: true]},
           {:code, :string, [optional: true]},
           {:kind, :enum, [default: :b, optional: true, values: [:a, :b]]},
           {:street, :string, []}
         ],
         []
       ),
       [
         """
           update_entity_type MyApp.Zone do
             # The create(...) suggested below can give :city a nil, so :city can't be required above it.
             # Tabs opened before the deploy expect a value in :city, so rows with none are missing there.
             # To show one there, give update_attribute old_clients_get: <value or expression> before the
             # migration is applied.
             update_attribute :city, optional: true
             # Tabs opened before the deploy expect a value in :code, so rows with none are missing there.
             # To show one there, give update_attribute old_clients_get: <value or expression> before the
             # migration is applied.
             update_attribute :code, default: nil, optional: true
             # The create(...) suggested below can give :kind a nil, so :kind can't be required above it.
             # Tabs opened before the deploy expect a value in :kind, so rows with none are missing there.
             # To show one there, give update_attribute old_clients_get: <value or expression> before the
             # migration is applied.
             update_attribute :kind, optional: true
           end

           update_entity_type MyApp.Trip do
         """,
         "    update_attribute :city, max_length: 9\n    update_attribute :kind, default: :b\n"
       ],
       [
         {"resolve! :attributes, deleted: [:city, :code, :kind, :street], added: [:m]",
          "add_attribute :m, :string, optional: true"},
         {"resolve! :move, attributes: [:city, :code, :kind, :street], to: MyApp.Zone\n", ""},
         {"    add_relationship :zone, MyApp.Zone, optional: true\n",
          "    add_relationship :zone, MyApp.Zone, optional: true, " <>
            "backfill: create(city: city, code: code, kind: kind, street: street)\n" <>
            Enum.map_join(~w(city code kind street), &"    delete_attribute :#{&1}\n")},
         {"resolve! :move, attributes: [:m], to: MyApp.Trip\n", ""},
         {"    add_relationship :trip, MyApp.Trip, optional: true\n",
          "    add_relationship :trip, MyApp.Trip, optional: true, " <>
            "backfill: create(m: m)\n"}
       ]}
    ]

    create_kind_ring = fn type ->
      String.replace(
        create_ring,
        "  add_relationship :boss, MyApp.Order\n",
        "  add_attribute :kind, #{type}\n"
      )
    end

    lifted_ring_cases = [
      {"an extract into a target losing an attribute, in a ring with a merge from it",
       "extract_ring_lifted_delete", [create_kind_ring.(":string")],
       Map.put(ring, MyApp.Zone, %{attributes: zone_fields}),
       [
         lifted.("update_attribute", ":kind", "MyApp.Carrier"),
         "  update_entity_type MyApp.Zone do\n    delete_attribute :kind\n  end\nend\n"
       ], ring_edits},
      {"an extract into a target turning an attribute optional with a new type, in a ring with a merge from it",
       "extract_ring_lifted_retype", [create_kind_ring.(":integer")],
       Map.put(ring, MyApp.Zone, %{
         attributes: [{:kind, :float, [optional: true]} | zone_fields]
       }),
       [
         lifted.("update_attribute", ":kind", "MyApp.Carrier"),
         "    update_attribute :kind, type: :float\n  end\nend\n"
       ], ring_edits},
      {"an extract into a target whose to-one turned to-many frees a column a fill takes, in a ring with a merge from it",
       "extract_ring_lifted_freed", [create_ring],
       Map.put(ring, MyApp.Zone, %{
         attributes: [{:boss_id, :string, []} | zone_fields],
         relationships: [{:boss, [MyApp.Order], []}]
       }),
       [
         lifted.("update_relationship", ":boss", "MyApp.Carrier"),
         "    update_relationship :boss, optional: false, type: [MyApp.Order]\n" <>
           "    # RESOLVE: :boss_id is required",
         "    #   update_relationship :boss, optional: false, type: [MyApp.Order]\n    resolve! :fill, "
       ],
       [
         {"resolve! :fill, attributes: [:boss_id]",
          "add_attribute :boss_id, :string, backfill: \"none\""}
         | ring_edits
       ]}
    ]

    for {label, dir, bodies, current, draft_lines, edits} <- [
          {"dropped values of an extract", "extract_dropped", [create_trip], extracted,
           ["#   #{line}, backfill: create(city: city,\n    #       street: street)  - "],
           [{move, ""}]},
          {"an extract", "extract_moved", [create_trip], extracted, [],
           [
             {move, ""},
             {"    #{line}\n", "    #{line}, backfill: create(city: city, street: street)\n"}
           ]},
          {"an extract into a required to-one", "extract_required", [create_trip],
           %{extracted | MyApp.Trip => %{relationships: [{:address, MyApp.Address, []}]}},
           ["#   add_relationship :address, MyApp.Address, backfill: create(city: city, "],
           [
             {"resolve! :fill, attributes: [:address]",
              "add_relationship :address, MyApp.Address, " <>
                "backfill: create(city: city, street: street)"}
           ]},
          {"an extract whose target, written below by name, gains what it takes",
           "extract_existing", ["create_entity_type MyApp.Zone\n", create_trip],
           %{
             MyApp.Zone => %{
               attributes: [{:city, :string, [optional: true]}, {:street, :string, []}]
             },
             MyApp.Trip => %{relationships: [{:zone, MyApp.Zone, [optional: true]}]}
           }, [],
           [
             {"resolve! :fill, attributes: [:street]",
              "add_attribute :street, :string, backfill: \"none\""},
             {"resolve! :move, attributes: [:city, :street], to: MyApp.Zone\n", ""},
             {"    add_relationship :zone, MyApp.Zone, optional: true\n",
              "    add_relationship :zone, MyApp.Zone, optional: true, " <>
                "backfill: create(city: city, street: street)\n"}
           ]},
          {"an extract whose to-one takes a deleted attribute's column", "extract_freed",
           [
             String.replace(
               create_trip,
               "create_entity_type MyApp.Trip do",
               "create_entity_type MyApp.Trip do\n  add_attribute :address_id, :string"
             )
           ], extracted, ["    delete_attribute :address_id\n\n    # RESOLVE: "],
           [
             {move, ""},
             {"    #{line}\n", "    #{line}, backfill: create(city: city, street: street)\n"}
           ]},
          {"an extract with the link the other way", "extract_reverse", [create_trip],
           %{
             MyApp.Address => %{
               attributes: trip_fields,
               relationships: [{:trip, MyApp.Trip, []}]
             },
             MyApp.Trip => %{}
           }, ["#   delete_relationship :tmp_address\n"],
           [
             {move,
              "add_relationship :tmp_address, MyApp.Address, optional: true, " <>
                "backfill: create(city: city, street: street, trip_id: id)\n" <>
                "    delete_relationship :tmp_address\n"}
           ]},
          {"a merge", "merge", [create_address, link_trip],
           %{MyApp.Trip => %{attributes: trip_fields}},
           ["#   add_attribute :city, :string, optional: true, backfill: address.city  - "],
           [
             {"resolve! :fill, attributes: [:city]",
              "add_attribute :city, :string, optional: true, backfill: address.city"},
             {"resolve! :fill, attributes: [:street]",
              "add_attribute :street, :string, backfill: address.street"}
           ]},
          {"an extract into a target whose required back link stands", "extract_back_link",
           [
             create_trip,
             """
             create_entity_type MyApp.Address do
               add_attribute :city, :string, optional: true
               add_attribute :street, :string
               add_relationship :trip, MyApp.Trip
             end
             """
           ],
           %{
             MyApp.Address => %{
               attributes: trip_fields,
               relationships: [{:trip, MyApp.Trip, []}]
             },
             MyApp.Trip => %{relationships: [link]}
           }, [],
           [
             {move, ""},
             {"    #{line}\n",
              "    #{line}, backfill: create(city: city, street: street, trip_id: id)\n"}
           ]},
          {"a merge from a target whose attributes change type and gain values", "merge_changed",
           [
             """
             create_entity_type MyApp.Address do
               add_attribute :kind, :enum, values: [:home]
               add_attribute :rank, :integer
             end
             """,
             link_trip
           ],
           %{
             MyApp.Address => %{
               attributes: [{:kind, :enum, [values: [:home, :work]]}, {:rank, :string, []}]
             },
             MyApp.Trip => %{
               attributes: [
                 {:kind, :enum, [optional: true, values: [:home]]},
                 {:rank, :integer, [optional: true]}
               ]
             }
           }, [],
           [
             {"resolve! :fill, attributes: [:kind, :rank]",
              "add_attribute :kind, :enum, optional: true, values: [:home], " <>
                "backfill: address.kind\n" <>
                "    add_attribute :rank, :integer, optional: true, backfill: address.rank"}
           ]},
          {"a merge from a target gaining a to-one in the attribute's place", "merge_replaced",
           [
             """
             create_entity_type MyApp.Address do
               add_attribute :street, :string
             end
             """,
             "create_entity_type MyApp.Street\n",
             link_trip
           ],
           %{
             MyApp.Address => %{
               relationships: [{:street, MyApp.Street, [optional: true]}]
             },
             MyApp.Street => %{},
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           }, [],
           [
             {"resolve! :fill, attributes: [:street]",
              "add_attribute :street, :string, optional: true, backfill: address.street"}
           ]},
          {"a merge from a target whose attribute could be renamed", "merge_renamed",
           [
             """
             create_entity_type MyApp.Address do
               add_attribute :street, :string
             end
             """,
             link_trip
           ],
           %{
             MyApp.Address => %{attributes: [{:line, :string, []}]},
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           }, [],
           [
             {"resolve! :fill, attributes: [:street]",
              "add_attribute :street, :string, optional: true, backfill: address.street"},
             {"resolve! :attributes, deleted: [:street], added: [:line]",
              "rename_attribute :street, :line"}
           ]},
          {"a merge and an extract of one target", "merge_extract",
           [
             """
             create_entity_type MyApp.Address do
               add_attribute :street, :string
               add_attribute :zip, :string
             end

             create_entity_type MyApp.Order do
               add_relationship :address, MyApp.Address, optional: true
             end

             create_entity_type MyApp.Trip do
               add_attribute :street, :string
             end
             """
           ],
           %{
             MyApp.Address => %{attributes: [{:street, :string, []}]},
             MyApp.Order => %{attributes: [{:zip, :string, [optional: true]}]},
             MyApp.Trip => %{relationships: [link]}
           }, [],
           [
             {"resolve! :fill, attributes: [:zip]",
              "add_attribute :zip, :string, optional: true, backfill: address.zip"},
             {"resolve! :move, attributes: [:street], to: MyApp.Address\n", ""},
             {"    #{line}\n", "    #{line}, backfill: create(street: street)\n"}
           ]},
          {"a merge from a target whose delete ends a cycle another fill closes", "merge_cycle",
           [
             """
             create_entity_type MyApp.Order do
             end

             create_entity_type MyApp.Address do
               add_attribute :code, :string
               add_attribute :street, :string
               add_relationship :order, MyApp.Order
               add_unique [:code, :order]
             end

             update_entity_type MyApp.Order do
               add_relationship :place, MyApp.Address, optional: true
             end
             """,
             link_trip
           ],
           %{
             MyApp.Address => %{attributes: [{:code, :string, []}]},
             MyApp.Order => %{
               relationships: [
                 {:address, MyApp.Address, []},
                 {:place, MyApp.Address, [optional: true]}
               ]
             },
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           },
           [
             "  update_entity_type MyApp.Address do\n    delete_unique [:code, :order]\n" <>
               "    delete_relationship :order\n  end\n\n  update_entity_type MyApp.Order do\n"
           ],
           [
             {"resolve! :fill, attributes: [:address]",
              "add_relationship :address, MyApp.Address, backfill: place.id"},
             {"resolve! :fill, attributes: [:street]",
              "add_attribute :street, :string, optional: true, backfill: address.street"}
           ]},
          {"a merge from a target whose delete ends a cycle a change of target closes",
           "merge_retarget_delete",
           [
             """
             create_entity_type MyApp.Depot

             create_entity_type MyApp.Aaa do
               add_relationship :place, MyApp.Depot
             end

             create_entity_type MyApp.Address do
               add_attribute :street, :string
               add_relationship :order, MyApp.Aaa
             end
             """,
             link_trip
           ],
           %{
             MyApp.Aaa => %{relationships: [{:place, MyApp.Address, []}]},
             MyApp.Address => %{attributes: [{:street, :string, []}]},
             MyApp.Depot => %{},
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           }, [], [merged_street]},
          {"a merge from a target whose to-many ends a cycle a change of target closes",
           "merge_retarget_widen",
           [
             """
             create_entity_type MyApp.Depot

             create_entity_type MyApp.Aaa do
               add_relationship :place, MyApp.Depot
             end

             create_entity_type MyApp.Address do
               add_attribute :street, :string
               add_relationship :order, MyApp.Aaa
             end
             """,
             link_trip
           ],
           %{
             MyApp.Aaa => %{relationships: [{:place, MyApp.Address, []}]},
             MyApp.Address => %{
               attributes: [{:street, :string, []}],
               relationships: [{:order, [MyApp.Aaa], []}]
             },
             MyApp.Depot => %{},
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           }, [], [merged_street]},
          {"a merge from a target whose to-one turns into a to-many of a created type",
           "merge_widen_created",
           [
             """
             create_entity_type MyApp.Depot

             create_entity_type MyApp.Aaa do
               add_relationship :place, MyApp.Depot
             end

             create_entity_type MyApp.Address do
               add_attribute :street, :string
               add_relationship :order, MyApp.Aaa
             end
             """,
             link_trip
           ],
           %{
             MyApp.Aaa => %{relationships: [{:place, MyApp.Depot, []}]},
             MyApp.Address => %{
               attributes: [{:street, :string, []}],
               relationships: [{:order, [MyApp.Zone], []}]
             },
             MyApp.Depot => %{},
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]},
             MyApp.Zone => %{}
           },
           [
             "create_entity_type MyApp.Zone do\n  end\n\n  update_entity_type MyApp.Address do\n    update_relationship"
           ], [merged_street]},
          {"a merge reading through a to-one that turns optional with a new target",
           "merge_retarget_read",
           [
             """
             create_entity_type MyApp.Depot

             create_entity_type MyApp.Order do
               add_attribute :name, :string
             end

             create_entity_type MyApp.Address do
               add_attribute :street, :string
               add_relationship :boss, MyApp.Order
             end
             """,
             link_trip
           ],
           %{
             MyApp.Address => %{
               attributes: [{:street, :string, []}],
               relationships: [{:boss, MyApp.Depot, [optional: true]}]
             },
             MyApp.Depot => %{},
             MyApp.Order => %{attributes: [{:name, :string, []}]},
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           }, [],
           [
             {"resolve! :fill, attributes: [:street]",
              "add_attribute :street, :string, optional: true, backfill: address.boss.name"}
           ]},
          {"a merge from a target whose to-one is pointed at the type losing its link to it",
           "merge_retarget_late",
           [
             """
             create_entity_type MyApp.Order

             create_entity_type MyApp.Address do
               add_attribute :street, :string
               add_relationship :order, MyApp.Order
             end

             create_entity_type MyApp.Trip do
               add_relationship :address, MyApp.Address
             end
             """
           ],
           %{
             MyApp.Address => %{
               attributes: [{:street, :string, []}],
               relationships: [{:order, MyApp.Trip, []}]
             },
             MyApp.Order => %{},
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           }, [], [merged_street]},
          {"a merge from a target whose change of target ends a cycle another fill closes",
           "merge_retarget_moved",
           [
             """
             create_entity_type MyApp.Depot

             create_entity_type MyApp.Order

             create_entity_type MyApp.Address do
               add_attribute :street, :string
               add_relationship :order, MyApp.Order
             end

             update_entity_type MyApp.Order do
               add_relationship :place, MyApp.Address, optional: true
             end
             """,
             link_trip
           ],
           %{
             MyApp.Address => %{
               attributes: [{:street, :string, []}],
               relationships: [{:order, MyApp.Depot, []}]
             },
             MyApp.Depot => %{},
             MyApp.Order => %{
               relationships: [
                 {:address, MyApp.Address, []},
                 {:place, MyApp.Address, [optional: true]}
               ]
             },
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           },
           [
             "\n\n  update_entity_type MyApp.Address do\n" <>
               "    update_relationship :order, type: MyApp.Depot\n  end\nend\n"
           ],
           [
             {"resolve! :fill, attributes: [:address]",
              "add_relationship :address, MyApp.Address, backfill: place.id"},
             merged_street
           ]},
          {"a merge from a target only loosening a to-one", "merge_loosened",
           [
             """
             create_entity_type MyApp.Order

             create_entity_type MyApp.Address do
               add_attribute :street, :string
               add_relationship :order, MyApp.Order
             end
             """,
             link_trip
           ],
           %{
             MyApp.Address => %{
               attributes: [{:street, :string, []}],
               relationships: [{:order, MyApp.Order, [optional: true]}]
             },
             MyApp.Order => %{},
             MyApp.Trip => %{attributes: [{:street, :string, [optional: true]}]}
           }, [],
           [
             {"resolve! :fill, attributes: [:street]",
              "add_attribute :street, :string, optional: true, backfill: address.street"}
           ]},
          {"a merge from a target losing the attributes, written above by name", "merge_late",
           [create_address, link_trip],
           %{MyApp.Address => %{}, MyApp.Trip => %{attributes: trip_fields}},
           [
             "\n\n  update_entity_type MyApp.Address do\n    delete_attribute :city\n" <>
               "    delete_attribute :street\n  end\nend\n"
           ],
           [
             {"resolve! :fill, attributes: [:city]",
              "add_attribute :city, :string, optional: true, backfill: address.city"},
             {"resolve! :fill, attributes: [:street]",
              "add_attribute :street, :string, backfill: address.street"}
           ]},
          {"an extract into a target relaxing a to-one, with one the other way",
           "extract_relaxed_to_one",
           [
             "create_entity_type MyApp.Boss\n",
             create_city_trip,
             """
             create_entity_type MyApp.Zone do
               add_attribute :city, :string
               add_attribute :m, :string, optional: true
               add_relationship :boss, MyApp.Boss
             end
             """
           ],
           %{
             MyApp.Boss => %{},
             MyApp.Trip => zone_trip,
             MyApp.Zone => %{
               attributes: [{:city, :string, []}],
               relationships: [
                 {:boss, MyApp.Boss, [optional: true]},
                 {:trip, MyApp.Trip, [optional: true]}
               ]
             }
           }, [], both_ways},
          {"an extract into a target relaxing an attribute, with one the other way",
           "extract_relaxed_attribute",
           [
             create_city_trip,
             """
             create_entity_type MyApp.Zone do
               add_attribute :city, :string
               add_attribute :kind, :string
               add_attribute :m, :string, optional: true
             end
             """
           ],
           %{
             MyApp.Trip => zone_trip,
             MyApp.Zone => %{
               attributes: [{:city, :string, []}, {:kind, :string, [optional: true]}],
               relationships: [{:trip, MyApp.Trip, [optional: true]}]
             }
           }, [], both_ways},
          {"an extract into a target losing a to-one, in a ring with a merge from it",
           "extract_ring_delete", [create_ring],
           Map.put(ring, MyApp.Zone, %{attributes: zone_fields}), [], ring_edits},
          {"an extract into a target whose to-one turns into a to-many, in a ring with a merge from it",
           "extract_ring_widen", [create_ring],
           Map.put(ring, MyApp.Zone, %{
             attributes: zone_fields,
             relationships: [{:boss, [MyApp.Order], []}]
           }), [], ring_edits},
          {"an extract into a target whose to-one turns optional with a new target, in a ring with a merge from it",
           "extract_ring_retarget", [create_ring],
           Map.merge(ring, %{
             MyApp.Depot => %{},
             MyApp.Zone => %{
               attributes: zone_fields,
               relationships: [{:boss, MyApp.Depot, [optional: true]}]
             }
           }),
           [
             lifted.("update_relationship", ":boss", "MyApp.Carrier"),
             "  update_entity_type MyApp.Zone do\n" <>
               "    update_relationship :boss, type: MyApp.Depot\n  end\nend\n"
           ], ring_edits},
          {"an extract into a target whose to-one turns optional with a new target, in a ring with a merge reading through the old one",
           "extract_ring_retarget_read", [create_named_ring],
           Map.merge(ring, %{
             MyApp.Depot => %{},
             MyApp.Order => %{attributes: [{:name, :string, []}]},
             MyApp.Zone => %{
               attributes: zone_fields,
               relationships: [{:boss, MyApp.Depot, [optional: true]}]
             }
           }), [],
           List.keyreplace(
             ring_edits,
             "resolve! :attributes, deleted: [:n], added: [:code]",
             0,
             {"resolve! :attributes, deleted: [:n], added: [:code]",
              "add_attribute :code, :string, optional: true, backfill: place.boss.name"}
           )},
          {"an extract into a target whose to-one turns optional pointing back at the source, in a ring with a merge from it",
           "extract_ring_retarget_back", [create_ring],
           Map.put(ring, MyApp.Zone, %{
             attributes: zone_fields,
             relationships: [{:boss, MyApp.Carrier, [optional: true]}]
           }),
           [
             "  update_entity_type MyApp.Zone do\n" <>
               gives_new_target.("MyApp.Carrier") <>
               "    update_relationship :boss, optional: true, type: MyApp.Carrier\n  end\n\n" <>
               "  update_entity_type MyApp.Carrier do\n"
           ], linked_ring_edits},
          {"an extract into a target whose to-one stays required pointing back at the source, in a ring with a merge from it",
           "extract_ring_retarget_required", [create_ring],
           Map.put(ring, MyApp.Zone, %{
             attributes: zone_fields,
             relationships: [{:boss, MyApp.Carrier, []}]
           }),
           [
             "  update_entity_type MyApp.Zone do\n" <>
               gives_new_target.("MyApp.Carrier") <>
               "    update_relationship :boss, type: MyApp.Carrier\n  end\n\n" <>
               "  update_entity_type MyApp.Carrier do\n"
           ], linked_ring_edits},
          {"an extract into a target whose optional to-one is pointed back at the source, in a ring with a merge from it",
           "extract_ring_retarget_optional",
           [
             String.replace(
               create_ring,
               "add_relationship :boss, MyApp.Order\n",
               "add_relationship :boss, MyApp.Order, optional: true\n"
             )
           ],
           Map.put(ring, MyApp.Zone, %{
             attributes: zone_fields,
             relationships: [{:boss, MyApp.Carrier, [optional: true]}]
           }),
           [
             "  update_entity_type MyApp.Zone do\n" <>
               gives_new_target.("MyApp.Carrier") <>
               "    update_relationship :boss, type: MyApp.Carrier\n  end\n\n" <>
               "  update_entity_type MyApp.Carrier do\n"
           ], linked_ring_edits},
          {"an extract into a target whose to-one turns optional pointing back at the source, written above it, with a merge reading through the old one",
           "extract_retarget_back_read", [create_named_ring],
           Map.merge(ring, %{
             MyApp.Order => %{attributes: [{:name, :string, []}]},
             MyApp.Trip => %{attributes: [{:code, :string, [optional: true]}]},
             MyApp.Zone => %{
               attributes: zone_fields,
               relationships: [{:boss, MyApp.Carrier, [optional: true]}]
             }
           }),
           [
             "  end\n\n  update_entity_type MyApp.Zone do\n" <>
               "    update_relationship :boss, optional: true, type: MyApp.Carrier\n  end\n\n" <>
               "  update_entity_type MyApp.Carrier do\n"
           ],
           [
             {"resolve! :attributes, deleted: [:n], added: [:code]",
              "add_attribute :code, :string, optional: true, backfill: place.boss.name\n" <>
                "    delete_attribute :n"}
             | Enum.take(linked_ring_edits, 2)
           ]}
          | unlinked_cases ++
              [unlinked_required_case] ++
              lifted_cases ++
              lifted_type_cases ++
              lifted_value_cases ++
              [lifted_two_creates_case] ++
              lifted_retarget_cases ++
              lifted_added_cases ++
              [lifted_retarget_each_other_case] ++
              temporary_link_cases ++
              [temporary_withheld_case, temporary_read_case, temporary_added_case] ++
              lifted_nil_cases ++ lifted_ring_cases
        ] do
      @tag :database
      test "writes a draft whose answer stands: #{label}" do
        opts = opts!("moves_#{unquote(dir)}")
        migrations = history([{"20260813091521000", Enum.join(unquote(bodies), "\n")}])
        current = model(unquote(Macro.escape(current)))

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        draft =
          path
          |> File.read!()
          |> answer_deletes()
          |> drop_kept_id_notes()

        for line <- unquote(draft_lines), do: assert(draft =~ normalize_newlines(line))

        answered =
          Enum.reduce(unquote(edits), draft, fn {from, to}, text ->
            assert [_before, _after] = String.split(text, from)
            String.replace(text, from, to)
          end)

        refute answered =~ ~r/^ *resolve!/m

        File.write!(path, answered)

        assert_builds(migrations, path, current, opts)
      end
    end

    # The history and current model of Trip and Zone each moving a value to the other, with the
    # given members of Zone besides.
    defp both_ways_case(old_members, attributes, relationships, extra_types \\ [MyApp.User]) do
      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Trip do
             add_attribute :city, :string
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :m, :string, optional: true
             #{old_members}
           end
           """}
        ])

      current =
        extra_types
        |> Map.new(&{&1, %{}})
        |> Map.merge(%{
          MyApp.Trip => %{
            attributes: [{:m, :string, [optional: true]}],
            relationships: [{:zone, MyApp.Zone, [optional: true]}]
          },
          MyApp.Zone => %{
            attributes: [{:city, :string, []} | attributes],
            relationships: [{:trip, MyApp.Trip, [optional: true]} | relationships]
          }
        })
        |> model()

      {migrations, current}
    end

    @tag :database
    test "writes what old tabs miss where a member turned optional above a create needs it" do
      opts = opts!("lifted_old_tabs")

      {migrations, current} =
        both_ways_case(
          """
          add_attribute :kind, :string
          add_attribute :rating, :integer
          add_attribute :state, :enum, values: [:a]
          """,
          [
            {:kind, :integer, [optional: true]},
            {:rating, :float, [optional: true]},
            {:state, :enum, [default: :b, optional: true, values: [:a, :b]]}
          ],
          []
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      for line <- [
            """
                # The create(...) suggested below gives no value for the attribute :kind, so the attribute
                # can't be required above it.
                # Tabs opened before the deploy expect a value in :kind, so rows with none are missing there.
                # To show one there, give update_attribute old_clients_get: <value or expression> before the
                # migration is applied.
                update_attribute :kind, optional: true

                # The create(...) suggested below gives no value for the attribute :rating, so the attribute
                # can't be required above it.
                update_attribute :rating, optional: true

                # The create(...) suggested below gives no value for the attribute :state, so the attribute
                # can't be required above it.
                # Tabs opened before the deploy expect a value in :state, so rows with none are missing there.
                # To show one there, give update_attribute old_clients_get: <value or expression> before the
                # migration is applied.
                update_attribute :state, optional: true
              end

              update_entity_type MyApp.Trip do
            """,
            """
                add_relationship :trip, MyApp.Trip, optional: true
                update_attribute :kind, type: :integer

                # Tabs opened before the deploy read :rating as :integer, so rows with none or with a value
                # that doesn't fit it are missing there.
                # To show another value there, in the rows whose value fits too, give the type change of
                # :rating old_clients_get: <value or expression> before the migration is applied. Rows it has
                # no value for are missing there then.
                update_attribute :rating, type: :float
                update_attribute :state, default: :b
            """
          ] do
        assert draft =~ normalize_newlines(line)
      end

      answers = [
        {"resolve! :attributes, deleted: [:city], added: [:m]",
         "add_attribute :m, :string, optional: true"},
        {"resolve! :move, attributes: [:city], to: MyApp.Zone\n", ""},
        {"    add_relationship :zone, MyApp.Zone, optional: true\n",
         "    add_relationship :zone, MyApp.Zone, optional: true, backfill: create(city: city)\n" <>
           "    delete_attribute :city, old_clients_get: \"\"\n"},
        {"resolve! :move, attributes: [:m], to: MyApp.Trip\n", ""},
        {"delete_attribute :m, old_clients_get: <value or expression>\n",
         "delete_attribute :m, old_clients_get: \"\"\n"},
        {"update_attribute :kind, optional: true\n",
         "update_attribute :kind, optional: true, old_clients_get: \"0\"\n"},
        {"update_attribute :rating, type: :float\n",
         "update_attribute :rating, type: :float, old_clients_get: 0\n"},
        {"update_attribute :state, optional: true\n",
         "update_attribute :state, optional: true, old_clients_get: :a\n"},
        {"add_enum_value :state, :b, after: :a\n",
         "add_enum_value :state, :b, after: :a, old_clients_get: :a\n"}
      ]

      answered =
        Enum.reduce(answers, answer_deletes(draft, 1), fn {from, to}, text ->
          assert [_before, _after] = String.split(text, from)
          String.replace(text, from, to)
        end)

      File.write!(path, answered)

      built = assert_builds(migrations, path, current, opts)

      old_model = Enum.reduce(migrations, Model.empty(), &Model.fold(&2, &1.ops))

      assert {:ok, _lens} = Lens.build(old_model, built.ops)
    end

    # The history and current model of Carrier creating rows of Trip with a value that can be nil,
    # Trip rows of Zone and Zone rows of Carrier, so Trip's block stands below the create of its
    # rows, with the given members of Trip and Zone.
    defp create_ring_case(
           old_trip,
           old_zone,
           zone,
           trip \\ [{:city, :string, []}],
           zone_links \\ []
         ) do
      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Carrier do
             add_attribute :city, :string, optional: true
           end

           create_entity_type MyApp.Zone do
             add_attribute :n, :string
             #{old_zone}
           end

           create_entity_type MyApp.Trip do
             add_attribute :city, :string
             #{old_trip}
           end
           """}
        ])

      current =
        model(%{
          MyApp.Carrier => %{
            attributes: [{:n, :string, [optional: true]}],
            relationships: [{:trip, MyApp.Trip, [optional: true]}]
          },
          MyApp.Zone => %{
            attributes: zone,
            relationships: [{:carrier, MyApp.Carrier, [optional: true]} | zone_links]
          },
          MyApp.Trip => %{
            attributes: trip,
            relationships: [{:zone, MyApp.Zone, [optional: true]}]
          }
        })

      {migrations, current}
    end

    test "writes a member optional above a create reading a value it needs from rows made without it" do
      opts = opts!("lifted_chain")

      # Zone creates rows of Trip too, so its block stands below Trip's create.
      {migrations, current} =
        create_ring_case(
          """
          add_attribute :kind, :string
          add_attribute :s, :string, optional: true
          add_attribute :x, :string, default: "x"
          """,
          """
          add_attribute :kind, :string
          add_attribute :s, :string
          add_attribute :x, :string
          """,
          [{:kind, :string, [max_length: 9, optional: true]}, {:x, :string, []}],
          [{:city, :string, []}, {:s, :string, [optional: true]}],
          [{:stop, MyApp.Trip, [optional: true]}]
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      [above, below] = String.split(draft, "update_entity_type MyApp.Carrier do", parts: 2)

      assert above =~
               normalize_newlines("""
                   # The create(...) suggested below gives no value for the attribute :kind, so the attribute
                   # can't be required above it.
                   update_attribute :kind, optional: true
               """)

      assert above =~ "    # The create(...) suggested below can give :kind a nil, so"
      assert below =~ "backfill: create(kind: kind, x:"
      assert below =~ "    update_attribute :kind, max_length: 9\n"
    end

    test "leaves a member below a create that passes over the rows giving it a nil" do
      opts = opts!("lifted_lone_nil")

      {migrations, current} =
        create_ring_case(
          "add_attribute :kind, :string",
          "add_attribute :kind, :string",
          [{:kind, :string, []}],
          [{:city, :string, [max_length: 9, optional: true]}]
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)
      [above, below] = String.split(draft, "backfill: create(city: city)", parts: 2)

      refute above =~ "max_length: 9"
      assert below =~ "    update_attribute :city, max_length: 9, optional: true\n"
    end

    test "says nothing of nils when a create passes over the rows made without what it reads" do
      opts = opts!("lifted_passed_over")

      {migrations, current} =
        create_ring_case(
          "add_attribute :kind, :string\n  add_attribute :x, :string",
          "",
          [{:kind, :string, [default: "k"]}, {:x, :string, [default: "x"]}]
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      assert draft =~ "    update_attribute :kind, optional: true\n"
      assert draft =~ "    update_attribute :x, optional: true\n"
      assert draft =~ "backfill: create(kind: kind, x:"
      refute draft =~ "nil is refused"
    end

    for {label, dir, old_trip, zone, refused} <- [
          {"with a default making the row", "default",
           "add_attribute :kind, :string\nadd_attribute :x, :string, default: \"x\", optional: true",
           [{:kind, :string, []}, {:x, :string, [optional: true]}], ":kind"},
          {"with a value to add", "gives", "add_attribute :kind, :string",
           [{:kind, :string, []}, {:y, :string, []}], ":kind"},
          {"with a nil to replace", "replaced",
           "add_attribute :kind, :string\nadd_attribute :x, :string, optional: true",
           [{:kind, :string, []}, {:x, :string, []}], ":kind or :x"}
        ] do
      test "says that a create reading a lifted member is refused over its nils #{label}" do
        opts = opts!("lifted_noted_#{unquote(dir)}")

        {migrations, current} =
          create_ring_case(
            unquote(old_trip),
            "add_attribute :y, :string",
            unquote(Macro.escape(zone))
          )

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        assert path
               |> File.read!()
               |> String.replace(~r/\s+(# *)?/, " ") =~
                 "but a row whose #{unquote(refused)} is nil is refused"
      end
    end

    # The history and current model of Zone losing its to-one to Order and gaining an attribute Order
    # declares, with Zone's block below the create of its rows.
    defp path_case(old_rank, rank, zone_rank) do
      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Order do
             #{old_rank}
           end

           create_entity_type MyApp.Carrier do
             add_attribute :city, :string
             add_attribute :n, :string
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :code, :string
             add_relationship :boss, MyApp.Order
           end

           create_entity_type MyApp.Trip do
             add_attribute :n, :string
             add_relationship :place, MyApp.Zone
           end
           """}
        ])

      current =
        model(%{
          MyApp.Carrier => %{
            attributes: [{:n, :string, []}],
            relationships: [{:zone, MyApp.Zone, [optional: true]}]
          },
          MyApp.Order => %{attributes: [rank]},
          MyApp.Trip => %{
            attributes: [{:code, :string, [optional: true]}],
            relationships: [{:carrier, MyApp.Carrier, [optional: true]}]
          },
          MyApp.Zone => %{
            attributes: [
              {:city, :string, []},
              {:code, :string, []},
              zone_rank
            ]
          }
        })

      {migrations, current}
    end

    test "says that a path through a to-one lifted above a create is refused over its nils" do
      opts = opts!("lifted_nil_path")

      {migrations, current} =
        path_case(
          "add_attribute :rank, :integer",
          {:rank, :integer, []},
          {:rank, :integer, [default: 0]}
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      assert draft =~ "    update_relationship :boss, optional: true\n"

      assert String.replace(draft, ~r/\s+(# *)?/, " ") =~
               "backfill: boss.rank - existing rows receive it, once, read through :boss, which is " <>
                 "deleted below, but a row it's nil in is refused, so give those a value, like " <>
                 "coalesce(boss.rank, <value>)"
    end

    test "says once that a path giving nils anyway is refused over them" do
      opts = opts!("lifted_nil_path_once")

      {migrations, current} =
        path_case(
          "add_attribute :rank, :integer, optional: true",
          {:rank, :integer, [optional: true]},
          {:rank, :integer, [default: 0]}
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft =
        path
        |> File.read!()
        |> String.replace(~r/\s+(# *)?/, " ")

      assert [_before, _after] = String.split(draft, "a row it's nil in is refused")
    end

    test "says nothing of nils when a path through a lifted to-one fills an optional attribute" do
      opts = opts!("lifted_nil_path_optional")

      {migrations, current} =
        path_case(
          "add_attribute :rank, :integer",
          {:rank, :integer, []},
          {:rank, :integer, [optional: true]}
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      assert draft =~ "    update_relationship :boss, optional: true\n"
      assert draft =~ "backfill: boss.rank"
      refute draft =~ "nil in is refused"
    end

    test "writes an attribute changing its type above a create giving it a nil" do
      opts = opts!("lifted_nil_type")

      {_migrations, current} = both_ways_case("", [{:code, :string, [optional: true]}], [])

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Trip do
             add_attribute :city, :string
             add_attribute :code, :string, optional: true
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :code, :integer
             add_attribute :m, :string, optional: true
           end
           """}
        ])

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      [above, below] =
        path
        |> File.read!()
        |> String.split("update_entity_type MyApp.Trip do", parts: 2)

      assert above =~ "    update_attribute :code, optional: true, type: :string\n"
      refute below =~ "update_attribute :code"
    end

    # A migration can't cast a column to an enum yet, so no answer to this draft would stand.
    test "writes an attribute turning into an enum above a create giving it a value" do
      opts = opts!("lifted_enum_type")

      {_migrations, current} =
        both_ways_case("", [{:kind, :enum, [default: :b, values: [:a, :b]]}], [])

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Trip do
             add_attribute :city, :string
             add_attribute :kind, :enum, values: [:a]
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :kind, :string
             add_attribute :m, :string, optional: true
           end
           """}
        ])

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      [above, below] =
        path
        |> File.read!()
        |> String.split("update_entity_type MyApp.Trip do", parts: 2)

      assert above =~ "    update_attribute :kind, default: :b, type: :enum, values: [:a, :b]\n"
      refute below =~ "update_attribute :kind"
    end

    test "writes what old tabs miss above the type change going above a create" do
      opts = opts!("lifted_type_notes")

      {_migrations, current} = both_ways_case("", [{:rating, :float, [min: 0.5]}], [])

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Trip do
             add_attribute :city, :string
             add_attribute :rating, :float
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :m, :string, optional: true
             add_attribute :rating, :integer
           end
           """}
        ])

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      [above, below] =
        path
        |> File.read!()
        |> String.split("update_entity_type MyApp.Trip do", parts: 2)

      assert above =~
               normalize_newlines("""
                   # The create(...) suggested below needs :rating to have its new type, so the type changes
                   # above it.
                   # Tabs opened before the deploy read :rating as :integer, so rows with a value that doesn't
                   # fit it are missing there.
                   # To show another value there, in the rows whose value fits too, give the type change of
                   # :rating old_clients_get: <value or expression> before the migration is applied. Rows it has
                   # no value for are missing there then.
                   update_attribute :rating, type: :float
               """)

      assert below =~ "    update_attribute :rating, min: 0.5\n"
      refute below =~ "read :rating as"
    end

    # Carrier creates rows of Zone giving :code, and Trip reads Zone's old :code through its :place.
    for {label, dir, carrier_code, zone_code, code, line, part} <- [
          {"an attribute changing its type", "type", ":string", ":integer", {:code, :string, []},
           "update_attribute :code, type: :string", "the type change of :code"},
          {"the values an enum gains", "values", ":enum, values: [:a, :b]", ":enum, values: [:a]",
           {:code, :enum, [values: [:a, :b]]}, "add_enum_value :code, :b, after: :a",
           "the new values of :code"}
        ] do
      test "leaves #{label} below a create giving it when a suggested path reads the attribute" do
        opts = opts!("lifted_path_#{unquote(dir)}")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.Carrier do
               add_attribute :code, #{unquote(carrier_code)}
               add_attribute :n, :string
             end

             create_entity_type MyApp.Zone do
               add_attribute :code, #{unquote(zone_code)}
             end

             create_entity_type MyApp.Trip do
               add_attribute :n, :string
               add_relationship :place, MyApp.Zone
             end
             """}
          ])

        {:code, old_type, old_opts} =
          migrations
          |> Enum.reduce(Model.empty(), &Model.fold(&2, &1.ops))
          |> then(&List.keyfind!(&1.entity_types[MyApp.Zone].attributes, :code, 0))

        current =
          model(%{
            MyApp.Carrier => %{
              attributes: [{:n, :string, []}],
              relationships: [{:zone, MyApp.Zone, [optional: true]}]
            },
            MyApp.Trip => %{
              attributes: [{:code, old_type, Keyword.put(old_opts, :optional, true)}],
              relationships: [{:carrier, MyApp.Carrier, [optional: true]}]
            },
            MyApp.Zone => %{attributes: [unquote(Macro.escape(code))]}
          })

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        draft = File.read!(path)

        [_above, below] = String.split(draft, "backfill: create(code: code)", parts: 2)

        assert below =~ ~r/backfill:\s+(# )?place\.code/
        assert [_before, after_path] = String.split(draft, "resolve! :attributes, deleted: [:n]")
        assert after_path =~ "    #{unquote(line)}\n"
        assert [_before, _after] = String.split(draft, unquote(line))

        assert String.replace(draft, ~r/\s+(# *)?/, " ") =~
                 "Write what the create needs of MyApp.Zone above it: #{unquote(part)}, below the " <>
                   "backfill reading it."
      end
    end

    # The create's values fit the enum before the file or only with the question answered.
    for {label, dir, trip_values, old_values, values, line, advice} <- [
          {"the values an enum gains below a create giving none of them", "none", "[:a]", "[:a]",
           [:a, :b], "add_enum_value :kind, :b, after: :a", "above it."},
          {"the question about an enum's values below a create giving one", "asked", "[:a, :b]",
           "[:a, :c]", [:a, :b], "resolve! :enum_values, attribute: :kind",
           "above it: the new values of :kind."}
        ] do
      test "leaves #{label}" do
        opts = opts!("lifted_enum_#{unquote(dir)}")

        {_migrations, current} =
          both_ways_case("", [{:kind, :enum, [values: unquote(values)]}], [])

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.User

             create_entity_type MyApp.Trip do
               add_attribute :city, :string
               add_attribute :kind, :enum, values: #{unquote(trip_values)}
             end

             create_entity_type MyApp.Zone do
               add_attribute :city, :string
               add_attribute :kind, :enum, values: #{unquote(old_values)}
               add_attribute :m, :string, optional: true
             end
             """}
          ])

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        [above, below] =
          path
          |> File.read!()
          |> String.split("backfill: create(city: city, kind:", parts: 2)

        refute above =~ "update_entity_type MyApp.Zone do"
        assert below =~ unquote(line)

        assert String.replace(below, ~r/\s+(# *)?/, " ") =~
                 "Write what the create needs of MyApp.Zone #{unquote(advice)}"
      end
    end

    # Zone is given as its attributes and to-ones before the file and after it. Trip's :city and :kind
    # move to it, and its :m to Trip.
    for {label, dir, old_members, attributes, relationships, parts} <- [
          {"an attribute it gives that is added there", "attribute", "",
           [{:city, :string, []}, {:kind, :string, [optional: true]}], [],
           "the add_attribute of :city and the add_attribute of :kind"},
          {"an attribute it gives that is a to-one above", "to_one",
           "add_attribute :city, :string\nadd_relationship :kind, MyApp.User",
           [{:city, :string, []}, {:kind, :string, []}], [],
           "the delete_relationship of :kind and the add_attribute of :kind"},
          {"the type change of an attribute it gives that needs a value", "type",
           "add_attribute :city, :string\nadd_attribute :kind, :integer, optional: true",
           [{:city, :string, []}, {:kind, :string, []}], [], "the type change of :kind"},
          {"the members it has to give that are added there", "gives",
           "add_attribute :city, :string\nadd_attribute :kind, :string",
           [{:city, :string, []}, {:code, :string, []}, {:kind, :string, []}],
           [{:owner, MyApp.User, []}],
           "the add_attribute of :code and the add_relationship of :owner"},
          {"a required attribute it leaves out whose delete waits for an answer",
           "waiting_attribute",
           "add_attribute :city, :string\nadd_attribute :code, :string\n" <>
             "add_attribute :kind, :string\nadd_attribute :rank, :string, default: \"none\"",
           [{:city, :string, []}, {:kind, :string, []}, {:note, :string, [optional: true]}], [],
           "an optional: true on :code, which is still required there"},
          {"a required to-one it leaves out whose delete waits for an answer", "waiting_to_one",
           "add_attribute :city, :string\nadd_attribute :kind, :string\n" <>
             "add_relationship :owner, MyApp.User", [{:city, :string, []}, {:kind, :string, []}],
           [{:boss, MyApp.User, [optional: true]}],
           "an optional: true on :owner, which is still required there"},
          {"no attribute turned optional above it, its delete waiting for nothing,", "relaxed",
           "add_attribute :city, :string\nadd_attribute :code, :string\n" <>
             "add_attribute :kind, :integer, optional: true",
           [{:city, :string, []}, {:kind, :string, []}], [], "the type change of :kind"},
          {"an attribute that can be renamed to one it has to give", "rename",
           "add_attribute :city, :string\nadd_attribute :code, :string\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:kind, :string, []}, {:rank, :string, []}], [],
           "an optional: true on :code, which is still required there, and the add_attribute of " <>
             ":rank, or the rename_attribute of :code to :rank instead"},
          {"an attribute that can be renamed to one of another type it has to give",
           "rename_type",
           "add_attribute :city, :string\nadd_attribute :code, :string\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:kind, :string, []}, {:rank, :integer, []}], [],
           "an optional: true on :code, which is still required there, and the add_attribute of " <>
             ":rank, or the rename_attribute of :code to :rank with its new type instead"},
          {"no rename of a to-one to one of another target it has to give", "rename_target",
           "add_attribute :city, :string\nadd_attribute :kind, :string\n" <>
             "add_relationship :owner, MyApp.User", [{:city, :string, []}, {:kind, :string, []}],
           [{:boss, MyApp.Zone, []}],
           "an optional: true on :owner, which is still required there, and the " <>
             "add_relationship of :boss"},
          {"an enum that can be renamed to one with more values it has to give", "rename_values",
           "add_attribute :city, :string\nadd_attribute :code, :enum, values: [:a]\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:kind, :string, []}, {:rank, :enum, [values: [:a, :b]]}], [],
           "an optional: true on :code, which is still required there, and the add_attribute of " <>
             ":rank, or the rename_attribute of :code to :rank with its new values instead"},
          {"what the new type can't take of an attribute that can be renamed to one it has to give",
           "rename_dropped",
           "add_attribute :city, :string\n" <>
             "add_attribute :code, :string, default: \"x\", max_length: 3\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:kind, :string, []}, {:rank, :integer, []}], [],
           "the add_attribute of :rank, or the rename_attribute of :code to :rank with " <>
             "default: nil, max_length: nil and its new type instead"},
          {"no rename of an attribute to one whose type its values can't follow to",
           "rename_unsupported",
           "add_attribute :city, :string\nadd_attribute :code, :boolean\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:kind, :string, []}, {:rank, :date, []}], [],
           "an optional: true on :code, which is still required there, and the add_attribute of " <>
             ":rank"},
          {"an optional attribute that can be renamed to one it has to give", "rename_optional",
           "add_attribute :city, :string\nadd_attribute :code, :string, optional: true\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:kind, :string, []}, {:rank, :string, []}], [],
           "the add_attribute of :rank, or the rename_attribute of :code to :rank instead"},
          {"an optional attribute that can be renamed to one of another type it has to give",
           "rename_optional_type",
           "add_attribute :city, :string\nadd_attribute :code, :string, optional: true\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:kind, :string, []}, {:rank, :integer, []}], [],
           "the add_attribute of :rank, or the rename_attribute of :code to :rank with its new " <>
             "type instead"},
          {"two attributes that can be renamed to one it has to give", "rename_two",
           "add_attribute :city, :string\nadd_attribute :code, :string\n" <>
             "add_attribute :kind, :string\nadd_attribute :label, :string",
           [{:city, :string, []}, {:kind, :string, []}, {:rank, :string, []}], [],
           "an optional: true on :code, which is still required there, an optional: true on " <>
             ":label, which is still required there, and the add_attribute of :rank, or the " <>
             "rename_attribute of :code or :label to :rank instead"},
          {"a to-one in the place of an attribute it gives that can be renamed to one it doesn't",
           "room", "add_attribute :city, :string\nadd_relationship :kind, MyApp.User",
           [{:city, :string, []}, {:kind, :string, []}], [{:boss, MyApp.User, [optional: true]}],
           "the delete_relationship of :kind, or its rename_relationship to :boss with " <>
             "optional: true, and the add_attribute of :kind"},
          {"a to-one in the place of an attribute it gives that can be renamed to one it has to give",
           "room_needed", "add_attribute :city, :string\nadd_relationship :kind, MyApp.User",
           [{:city, :string, []}, {:kind, :string, []}], [{:boss, MyApp.User, []}],
           "the delete_relationship of :kind, the add_relationship of :boss, or the " <>
             "rename_relationship of :kind to :boss instead, and the add_attribute of :kind"},
          {"no rename to a to-one whose column another attribute holds", "room_held",
           "add_attribute :boss_id, :string\nadd_attribute :city, :string\n" <>
             "add_relationship :kind, MyApp.User", [{:city, :string, []}, {:kind, :string, []}],
           [{:boss, MyApp.User, [optional: true]}],
           "the delete_relationship of :kind, an optional: true on :boss_id, which is still " <>
             "required there, and the add_attribute of :kind, or the rename_attribute of " <>
             ":boss_id to :kind instead"},
          {"one rename of two members taking each other's columns", "room_swapped",
           "add_attribute :boss_id, :string\nadd_attribute :city, :string\n" <>
             "add_attribute :kind, :string\nadd_relationship :owner, MyApp.User",
           [{:city, :string, []}, {:kind, :string, []}, {:owner_id, :string, []}],
           [{:boss, MyApp.User, []}],
           "the delete_attribute of :boss_id, the delete_relationship of :owner, the " <>
             "add_attribute of :owner_id, or the rename_attribute of :boss_id to :owner_id " <>
             "instead, and the add_relationship of :boss"},
          {"a to-one turning into a to-many whose column an attribute it has to give takes",
           "column_to_many",
           "add_attribute :city, :string\nadd_attribute :kind, :string\n" <>
             "add_relationship :owner, MyApp.User",
           [{:city, :string, []}, {:kind, :string, []}, {:owner_id, :string, []}],
           [{:owner, [MyApp.User], []}],
           "the change of :owner to a to-many and the add_attribute of :owner_id"},
          {"a to-one whose column an attribute it has to give takes", "column_to_one",
           "add_attribute :city, :string\nadd_attribute :kind, :string\n" <>
             "add_relationship :owner, MyApp.User",
           [{:city, :string, []}, {:kind, :string, []}, {:owner_id, :string, []}], [],
           "the delete_relationship of :owner and the add_attribute of :owner_id"},
          {"an attribute whose column a to-one it has to give takes", "column_attribute",
           "add_attribute :city, :string\nadd_attribute :kind, :string\n" <>
             "add_attribute :owner_id, :string", [{:city, :string, []}, {:kind, :string, []}],
           [{:owner, MyApp.User, []}],
           "the delete_attribute of :owner_id and the add_relationship of :owner"},
          {"the type change of an attribute it has to give", "gives_type",
           "add_attribute :city, :string\nadd_attribute :code, :integer, optional: true\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:code, :string, []}, {:kind, :string, []}], [],
           "the type change of :code"},
          {"the new values of an enum it has to give", "gives_values",
           "add_attribute :city, :string\nadd_attribute :code, :enum, values: [:a, :c]\n" <>
             "add_attribute :kind, :string",
           [{:city, :string, []}, {:code, :enum, [values: [:a, :b]]}, {:kind, :string, []}], [],
           "the new values of :code"},
          {"the new target of a to-one it has to give", "gives_target",
           "add_attribute :city, :string\nadd_attribute :kind, :string\n" <>
             "add_relationship :boss, MyApp.Trip, optional: true",
           [{:city, :string, []}, {:kind, :string, []}], [{:boss, MyApp.User, []}],
           "the new target of :boss"}
        ] do
      test "names #{label} in what a create needs above it" do
        opts = opts!("missing_#{unquote(dir)}")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.User

             create_entity_type MyApp.Trip do
               add_attribute :city, :string
               add_attribute :kind, :string
             end

             create_entity_type MyApp.Zone do
               add_attribute :m, :string, optional: true
               #{unquote(old_members)}
             end
             """}
          ])

        current =
          model(%{
            MyApp.User => %{},
            MyApp.Trip => %{
              attributes: [{:m, :string, [optional: true]}],
              relationships: [{:zone, MyApp.Zone, [optional: true]}]
            },
            MyApp.Zone => %{
              attributes: unquote(Macro.escape(attributes)),
              relationships: [
                {:trip, MyApp.Trip, [optional: true]} | unquote(Macro.escape(relationships))
              ]
            }
          })

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        text =
          path
          |> File.read!()
          |> String.replace(~r/\s+(# *)?/, " ")

        assert text =~ "Write what the create needs of MyApp.Zone above it: #{unquote(parts)}."
      end
    end

    # Zone's :kind gives its place to an attribute that Trip's create gives, and Zone reads User through
    # it.
    test "names a spare name for a to-one a create needs gone above it when a path below goes through it" do
      opts = opts!("missing_read_through")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User do
             add_attribute :n, :string
           end

           create_entity_type MyApp.Trip do
             add_attribute :kind, :string
           end

           create_entity_type MyApp.Zone do
             add_attribute :m, :string, optional: true
             add_relationship :kind, MyApp.User
           end
           """}
        ])

      current =
        model(%{
          MyApp.User => %{},
          MyApp.Trip => %{
            attributes: [{:m, :string, [optional: true]}],
            relationships: [{:zone, MyApp.Zone, [optional: true]}]
          },
          MyApp.Zone => %{
            attributes: [{:kind, :string, []}, {:n, :string, [optional: true]}],
            relationships: [{:trip, MyApp.Trip, [optional: true]}]
          }
        })

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      text =
        path
        |> File.read!()
        |> String.replace(~r/\s+(# *)?/, " ")

      assert text =~ "backfill: kind.n"

      assert text =~
               "Write what the create needs of MyApp.Zone above it: the " <>
                 "rename_relationship of :kind to a spare name with optional: true, for the backfill " <>
                 "reading it, and the add_attribute of :kind."
    end

    # Zone's block has a line that needs a value, so it stays below Trip's create, and its own create
    # reads the attribute whose name Trip's needs.
    test "names a spare name for an attribute a create needs gone above it when the target's own create reads it" do
      opts = opts!("missing_read_by_create")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Trip do
             add_attribute :city, :string
             add_relationship :kind, MyApp.User
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :kind, :string
           end
           """}
        ])

      current =
        model(%{
          MyApp.User => %{},
          MyApp.Trip => %{
            attributes: [{:kind, :string, []}],
            relationships: [{:zone, MyApp.Zone, [optional: true]}]
          },
          MyApp.Zone => %{
            attributes: [{:city, :string, []}],
            relationships: [{:kind, MyApp.User, []}, {:trip, MyApp.Trip, [optional: true]}]
          }
        })

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      text =
        path
        |> File.read!()
        |> String.replace(~r/\s+(# *)?/, " ")

      assert text =~ "backfill: create(kind: kind)"

      assert text =~
               "Write what the create needs of MyApp.Zone above it: the rename_attribute of :kind " <>
                 "to a spare name, for the backfill reading it, and the add_relationship of :kind."
    end

    # Trip's :rank moves to Zone, where it's optional, and Trip can hold a nil there.
    test "names the optional: true of a rename to an attribute a create can give a nil" do
      opts = opts!("missing_rename_nil")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Trip do
             add_attribute :city, :string
             add_attribute :rank, :string, optional: true
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :code, :string
             add_attribute :m, :string, optional: true
           end
           """}
        ])

      current =
        model(%{
          MyApp.Trip => %{
            attributes: [{:m, :string, [optional: true]}],
            relationships: [{:zone, MyApp.Zone, [optional: true]}]
          },
          MyApp.Zone => %{
            attributes: [{:city, :string, []}, {:rank, :string, [optional: true]}],
            relationships: [{:trip, MyApp.Trip, [optional: true]}]
          }
        })

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      text =
        path
        |> File.read!()
        |> String.replace(~r/\s+(# *)?/, " ")

      assert text =~
               "Write what the create needs of MyApp.Zone above it: an optional: true on :code, " <>
                 "which is still required there, and the add_attribute of :rank, or the " <>
                 "rename_attribute of :code to :rank with optional: true instead."
    end

    # Zone's :code turns optional above Trip's create, by a line of the draft or by the developer, and
    # Zone's own create moves it to Trip, together with :m, which the rows made above hold a value in.
    for {label, dir, attributes, named} <- [
          {"the draft makes optional", "lifted", [{:city, :string, []}],
           "update_attribute :code, optional: true"},
          {"the developer has to make optional", "advised",
           [{:city, :string, []}, {:rank, :string, []}],
           "above it: an optional: true on :code, which is still required there, and the " <>
             "add_attribute of :rank."}
        ] do
      test "says a create is refused over a nil in an attribute #{label} above it" do
        opts = opts!("nil_note_#{unquote(dir)}")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.Trip do
               add_attribute :city, :string
               add_attribute :rank, :string
             end

             create_entity_type MyApp.Zone do
               add_attribute :city, :string
               add_attribute :code, :string
               add_attribute :m, :string, default: "x"
             end
             """}
          ])

        current =
          model(%{
            MyApp.Trip => %{
              attributes: [{:code, :string, []}, {:m, :string, [optional: true]}],
              relationships: [{:zone, MyApp.Zone, [optional: true]}]
            },
            MyApp.Zone => %{
              attributes: unquote(Macro.escape(attributes)),
              relationships: [{:trip, MyApp.Trip, [optional: true]}]
            }
          })

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        text =
          path
          |> File.read!()
          |> String.replace(~r/\s+(# *)?/, " ")

        assert text =~
                 "but a row whose :code is nil is refused, so give it a value, like code: " <>
                   "coalesce(code, <value>)"

        # No rename of :code, which would take away the name the create reads.
        assert text =~ unquote(named)
      end
    end

    # Trip reads Zone's :n, so Zone's block stays below the temporary to-one's create.
    # A to-many can't become a to-one above the create either.
    for {label, dir, old_link, link_opts, named} <- [
          {"added there", "added", "", [optional: true], ": the add_relationship of :trip"},
          {"changing its target in a question there", "retargeted",
           "add_relationship :trip, MyApp.User, optional: true", [], ": the new target of :trip"},
          {"a to-many above, which no line can change", "narrowed",
           "add_relationship :trip, [MyApp.Trip]", [optional: true], ""}
        ] do
      test "says what a temporary to-one's create needs above it when it links back through a to-one #{label}" do
        opts = opts!("missing_link_#{unquote(dir)}")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.User

             create_entity_type MyApp.Zone do
               add_attribute :n, :string
               add_attribute :p, :string, optional: true
               #{unquote(old_link)}
             end

             create_entity_type MyApp.Trip do
               add_attribute :p, :string
               add_relationship :zone, MyApp.Zone, optional: true
             end
             """}
          ])

        current =
          model(%{
            MyApp.User => %{},
            MyApp.Trip => %{attributes: [{:n, :string, [optional: true]}]},
            MyApp.Zone => %{
              attributes: [{:p, :string, [optional: true]}],
              relationships: [{:trip, MyApp.Trip, unquote(link_opts)}]
            }
          })

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        assert path
               |> File.read!()
               |> String.replace(~r/\s+(# *)?/, " ") =~
                 "Write what the create needs of MyApp.Zone above it#{unquote(named)}."
      end
    end

    test "writes an attribute optional above a create giving a to-one that takes over its name" do
      opts = opts!("lifted_name")
      {migrations, current} = both_ways_case("add_attribute :trip, :string", [], [])

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      [above, below] =
        path
        |> File.read!()
        |> String.split("update_entity_type MyApp.Trip do", parts: 2)

      # Zone gets a to-one :trip below, so the comment says which :trip the create leaves out.
      assert above =~
               normalize_newlines("""
                   # The create(...) suggested below gives no value for the attribute :trip, so the attribute
                   # can't be required above it.
                   update_attribute :trip, optional: true
               """)

      assert below =~ "backfill: create(city: city)"
      refute below =~ "trip_id:"
    end

    test "keeps a type a path reads below the reader, whose temporary to-one's create needs a to-one added there" do
      opts = opts!("temporary_read_added")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Zone do
             add_attribute :n, :string
             add_attribute :p, :string, optional: true
           end

           create_entity_type MyApp.Trip do
             add_attribute :p, :string
             add_relationship :zone, MyApp.Zone, optional: true
           end
           """}
        ])

      current =
        model(%{
          MyApp.Trip => %{attributes: [{:n, :string, [optional: true]}]},
          MyApp.Zone => %{
            attributes: [{:p, :string, [optional: true]}],
            relationships: [{:trip, MyApp.Trip, [optional: true]}]
          }
        })

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      assert [above, _below] =
               String.split(draft, "    add_relationship :trip, MyApp.Trip, optional: true\n")

      assert above =~ "backfill: zone.n"
      assert above =~ "add_relationship :tmp_zone, MyApp.Zone, optional: true, backfill: create("
    end

    # A temporary to-one's create needs a to-one the developer adds to it. The order holds a type twice
    # when lines of it go above the others.
    for {label, dir, body, current, order, lifted_line} <- [
          # Address's create needs Depot's :zone, and Depot's own create needs the :p Zone only gets below.
          {"keeps the first block of a cycle when its temporary to-one's create lacks only a to-one to add",
           "temporary_only_added",
           """
           create_entity_type MyApp.Order

           create_entity_type MyApp.Address do
             add_attribute :q, :string
           end

           create_entity_type MyApp.Depot do
             add_attribute :p, :string, optional: true
             add_attribute :q, :string, optional: true
             add_relationship :y, MyApp.Order
             add_relationship :zone, MyApp.Address, optional: true
           end

           create_entity_type MyApp.Zone do
             add_attribute :v, :string
           end
           """,
           %{
             MyApp.Address => %{
               attributes: [{:v, :string, [optional: true]}],
               relationships: [{:r, MyApp.Zone, [optional: true]}]
             },
             MyApp.Depot => %{
               attributes: [{:q, :string, []}],
               relationships: [{:y, MyApp.Address, [optional: true]}, {:zone, MyApp.Zone, []}]
             },
             MyApp.Order => %{},
             MyApp.Zone => %{attributes: [{:p, :string, []}]}
           }, ~w(Depot Address Zone Depot),
           "update_relationship :y, optional: true, type: MyApp.Address"},
          # Trip's create gives Zone's :zone an id of its new target, so the change stands above it.
          {"writes a change of target above a temporary to-one's create needing the to-one added",
           "temporary_added_retarget",
           """
           create_entity_type MyApp.Order

           create_entity_type MyApp.Address do
             add_attribute :q, :string
             add_attribute :w, :string, optional: true
           end

           create_entity_type MyApp.Trip do
             add_attribute :q, :string
             add_attribute :v, :string
           end

           create_entity_type MyApp.Zone do
             add_attribute :v, :string
             add_attribute :w, :string, optional: true
             add_relationship :r, MyApp.Address, optional: true
             add_relationship :zone, MyApp.Order
           end
           """,
           %{
             MyApp.Address => %{attributes: [{:w, :string, [optional: true]}]},
             MyApp.Order => %{},
             MyApp.Trip => %{
               attributes: [{:q, :string, []}],
               relationships: [{:s, MyApp.Address, [optional: true]}]
             },
             MyApp.Zone => %{
               attributes: [{:v, :string, []}],
               relationships: [
                 {:r, MyApp.Trip, [optional: true]},
                 {:z, MyApp.Address, [optional: true]},
                 {:zone, MyApp.Address, []}
               ]
             }
           }, ~w(Zone Trip Address Zone), "update_relationship :zone, type: MyApp.Address"}
        ] do
      test label do
        opts = opts!(unquote(dir))
        migrations = history([{"20260813091521000", unquote(body)}])
        current = model(unquote(Macro.escape(current)))

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        draft = File.read!(path)

        written =
          ~r/^  update_entity_type MyApp\.(\w+) do$/m
          |> Regex.scan(draft, capture: :all_but_first)
          |> Enum.concat()

        assert written == unquote(order)
        assert String.replace(draft, ~r/\s+(# *)?/, " ") =~ "giving :zone too"

        # The first block is the lifted one.
        [_module, first_block | _blocks] = String.split(draft, "  update_entity_type ")
        assert first_block =~ unquote(lifted_line)
      end
    end

    test "lifts nothing over a nil given by a create that leaves out its link back" do
      opts = opts!("unlinked_lone_nil")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Trip do
             add_attribute :city, :string, optional: true
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :m, :string, optional: true
           end
           """}
        ])

      # The create passes over a row holding a nil, whether :city takes one below or not.
      for {city_opts, dir, line} <- [
            {[max_length: 9, optional: true], "optional",
             "update_attribute :city, max_length: 9, optional: true"},
            {[max_length: 9], "required", "update_attribute :city, max_length: 9"}
          ] do
        opts = Keyword.update!(opts, :dir, &Path.join(&1, dir))
        File.mkdir_p!(opts[:dir])

        current =
          model(%{
            MyApp.Trip => %{
              attributes: [{:m, :string, [optional: true]}],
              relationships: [{:zone, MyApp.Zone, [optional: true]}]
            },
            MyApp.Zone => %{
              attributes: [{:city, :string, city_opts}],
              relationships: [{:trip, MyApp.Trip, [optional: true]}]
            }
          })

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        draft = File.read!(path)
        text = String.replace(draft, ~r/\s+(# *)?/, " ")

        assert text =~
                 "backfill: create(city: city) - each row holding a value gets a MyApp.Zone of " <>
                   "its own, with what it reads deleted below The answers above"

        refute draft =~ "a nil"
        assert [above, _below] = String.split(draft, "    " <> line <> "\n")
        assert above =~ "update_entity_type MyApp.Trip do"
      end
    end

    test "says that a create left without its link back makes a row for each row when it's given a value too" do
      opts = opts!("unlinked_gives")
      {migrations, current} = both_ways_case("", [{:code, :string, []}], [])

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      text =
        path
        |> File.read!()
        |> String.replace(~r/\s+(# *)?/, " ")

      assert text =~
               "backfill: create(city: city) - each row gets a MyApp.Zone of its own, with what it " <>
                 "reads deleted below, giving :code too"
    end

    # Each case gives Zone's :m, and Trip's attributes and options of its to-one to Zone.
    for {label, dir, m_opts, trip_attributes, link_opts} <- [
          {"the rows made above hold a value", "default", ", default: \"none\"",
           [{:m, :string, [optional: true]}], [optional: true]},
          {"the developer adds a value", "gives", ", optional: true",
           [{:code, :string, []}, {:m, :string, [optional: true]}], [optional: true]},
          {"the link back is required", "required", ", optional: true",
           [{:m, :string, [optional: true]}], []}
        ] do
      test "keeps the link back in the create below another making rows of its type when #{label}" do
        opts = opts!("linked_#{unquote(dir)}")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.Trip do
               add_attribute :city, :string
             end

             create_entity_type MyApp.Zone do
               add_attribute :city, :string
               add_attribute :m, :string#{unquote(m_opts)}
             end
             """}
          ])

        current =
          model(%{
            MyApp.Trip => %{
              attributes: unquote(Macro.escape(trip_attributes)),
              relationships: [{:zone, MyApp.Zone, unquote(link_opts)}]
            },
            MyApp.Zone => %{
              attributes: [{:city, :string, []}],
              relationships: [{:trip, MyApp.Trip, [optional: true]}]
            }
          })

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        text =
          path
          |> File.read!()
          |> String.replace(~r/\s+(# *)?/, " ")

        assert text =~ "leaves out :trip of MyApp.Zone"
        assert text =~ "backfill: create(m: m, zone_id: id)"
        refute text =~ "leaves out :zone"
      end
    end

    test "says that a create reading a member lifted above another is refused over its nils" do
      opts = opts!("lifted_nil_read")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Trip do
             add_attribute :city, :string
           end

           create_entity_type MyApp.Zone do
             add_attribute :city, :string
             add_attribute :kind, :string
           end
           """}
        ])

      current =
        model(%{
          MyApp.Trip => %{
            attributes: [{:kind, :string, []}],
            relationships: [{:zone, MyApp.Zone, [optional: true]}]
          },
          MyApp.Zone => %{
            attributes: [{:city, :string, []}],
            relationships: [{:trip, MyApp.Trip, []}]
          }
        })

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      assert draft =~ "    update_attribute :kind, optional: true\n  end\n"

      assert String.replace(draft, ~r/\s+(# *)?/, " ") =~
               "backfill: create(kind: kind, zone_id: id) - each row gets a MyApp.Trip of its own, " <>
                 "with what it reads deleted below, but a row whose :kind is nil is refused, so " <>
                 "give it a value, like kind: coalesce(kind, <value>)"
    end

    test "writes the way out of a change of target below the line turning the to-one optional" do
      opts = opts!("lifted_retarget_notes")

      {migrations, current} =
        both_ways_case(
          "add_relationship :boss, MyApp.User",
          [],
          [{:boss, MyApp.Team, [optional: true]}],
          [MyApp.Team, MyApp.User]
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      assert draft =~
               normalize_newlines("""
                   # The create(...) suggested below gives no value for the to-one :boss, so the to-one can't be
                   # required above it.
                   update_relationship :boss, optional: true
                 end
               """)

      assert draft =~
               normalize_newlines("""
                   # The rows keep the ids they hold in :boss, so this works only when :boss is empty or each id
                   # is also a MyApp.Team's - otherwise the migration is refused.
                   # To drop the values instead, write delete_relationship :boss and add_relationship :boss,
                   # MyApp.Team, optional: true in place of this line.
                   update_relationship :boss, type: MyApp.Team
               """)
    end

    test "writes why a change of target goes above a create before the way out of it" do
      opts = opts!("lifted_retarget_reason")

      {migrations, current} =
        both_ways_case(
          "add_relationship :boss, MyApp.User",
          [],
          [{:boss, MyApp.Trip, [optional: true]}]
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      [above, below] =
        path
        |> File.read!()
        |> String.split("update_entity_type MyApp.Trip do", parts: 2)

      assert above =~
               normalize_newlines("""
                   # The create(...) suggested below needs :boss to point to MyApp.Trip, so its target changes
                   # above it.
                   # The rows keep the ids they hold in :boss, so this works only when :boss is empty or each id
                   # is also a MyApp.Trip's - otherwise the migration is refused.
                   # To drop the values instead, write delete_relationship :boss and add_relationship :boss,
                   # MyApp.Trip, optional: true in place of this line.
                   update_relationship :boss, optional: true, type: MyApp.Trip
               """)

      refute below =~ "update_relationship :boss"
    end

    test "writes what old tabs miss above the line turning a to-one optional when its type may be renamed" do
      opts = opts!("lifted_renamed_notes")

      {migrations, current} =
        both_ways_case(
          "add_relationship :boss, MyApp.User",
          [],
          [{:boss, MyApp.Team, [optional: true]}],
          [MyApp.Team]
        )

      assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

      draft = File.read!(path)

      assert draft =~
               normalize_newlines("""
                   # The create(...) suggested below gives no value for the to-one :boss, so the to-one can't be
                   # required above it.
                   # If MyApp.Team is MyApp.User renamed:
                   # Tabs opened before the deploy expect a value in :boss, so rows with none are missing there.
                   # To show one there, give update_relationship old_clients_get: <entity or id> before the
                   # migration is applied.
                   update_relationship :boss, optional: true
                 end
               """)

      assert draft =~
               normalize_newlines("""
                   # If MyApp.Team isn't MyApp.User renamed:
                   # The rows keep the ids they hold in :boss, so this works only when :boss is empty or each id
                   # is also a MyApp.Team's - otherwise the migration is refused.
                   # To drop the values instead, write delete_relationship :boss and add_relationship :boss,
                   # MyApp.Team, optional: true in place of this line.
                   update_relationship :boss, type: MyApp.Team
               """)
    end

    # The create can give a value the target gains, or leave out an attribute whose new default is one,
    # so the target's block comes first, whichever name sorts first.
    for {label, dir, target, link} <- [
          {"before", "extract_values_before", MyApp.Address, :address},
          {"after", "extract_values_after", MyApp.Zone, :zone}
        ] do
      @tag :database
      test "writes the values a create's target gains above it, for a target sorting #{label} the source" do
        opts = opts!(unquote(dir))
        target = unquote(target)
        link = unquote(link)

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type #{inspect(target)} do
               add_attribute :kind, :enum, values: [:home]
               add_attribute :state, :enum, default: :new, values: [:new]
             end

             create_entity_type MyApp.Trip do
               add_attribute :kind, :enum, values: [:home, :work]
             end
             """}
          ])

        current =
          model(%{
            target => %{
              attributes: [
                {:kind, :enum, [values: [:home, :work]]},
                {:state, :enum, [default: :open, values: [:new, :open]]}
              ]
            },
            MyApp.Trip => %{relationships: [{link, target, [optional: true]}]}
          })

        assert {:ok, path, _question_lines} = amend(migrations, nil, current, opts)

        draft =
          path
          |> File.read!()
          |> answer_deletes()

        assert [target_block, source_block] =
                 draft
                 |> String.split(~r/(?=update_entity_type )/)
                 |> Enum.drop(1)

        assert target_block =~ "update_entity_type #{inspect(target)} do\n"
        assert target_block =~ "add_enum_value :kind, :work"
        assert target_block =~ "add_enum_value :state, :open"
        assert target_block =~ "update_attribute :state, default: :open"

        line = "add_relationship #{inspect(link)}, #{inspect(target)}, optional: true"
        move = "resolve! :move, attributes: [:kind], to: #{inspect(target)}\n"

        assert [_before, _after] = String.split(source_block, "    #{line}\n")
        assert [_before, _after] = String.split(source_block, move)

        answered =
          draft
          |> String.replace(move, "")
          |> String.replace("    #{line}\n", "    #{line}, backfill: create(kind: kind)\n")

        refute answered =~ ~r/^ *resolve!/m

        File.write!(path, answered)

        assert_builds(migrations, path, current, opts)
      end
    end

    # The lines offered first, filled in by the generator, stand as written once the values are moved.
    for {label, dir, trip_links, address_links, {from, to}, values} <- [
          {"through a required to-one", "old_values_required", [{:address, MyApp.Address, []}],
           [],
           {"resolve! :fill, attributes: [:address]",
            "add_relationship :address, MyApp.Address, " <>
              "backfill: create(city: city, street: street)"},
           ["address.city", "address.street"]},
          {"through an optional to-one", "old_values_optional", [link], [],
           {"#{move}    #{line}\n", "#{line}, backfill: create(city: city, street: street)\n"},
           ["address.city", "address.street"]},
          {"by the rows pointing at this one", "old_values_reverse", [],
           [{:trip, MyApp.Trip, []}],
           {move,
            "add_relationship :tmp_address, MyApp.Address, optional: true, " <>
              "backfill: create(city: city, street: street, trip_id: id)\n" <>
              "    delete_relationship :tmp_address\n"},
           [
             "fn id -> MyApp.Address |> filter(trip_id == ^id) |> most_common(city) end",
             "fn id -> MyApp.Address |> filter(trip_id == ^id) |> most_common(street) end"
           ]}
        ] do
      @tag :database
      test "writes what old tabs get for moved attributes: #{label}" do
        opts = opts!(unquote(dir))
        migrations = history([{"20260813091521000", unquote(create_trip)}])

        current =
          model(%{
            MyApp.Address => %{
              attributes: unquote(Macro.escape(trip_fields)),
              relationships: unquote(Macro.escape(address_links))
            },
            MyApp.Trip => %{relationships: unquote(Macro.escape(trip_links))}
          })

        assert {:ok, path, [_first, _second, _third]} = amend(migrations, nil, current, opts)

        draft =
          path
          |> File.read!()
          |> answer_deletes(0)

        [city, street] = unquote(values)

        assert draft =~ "    delete_attribute :city, old_clients_get: #{city}\n"
        assert draft =~ "    delete_attribute :street, old_clients_get: #{street}\n"

        assert [_before, _after] = String.split(draft, unquote(from))

        answered = String.replace(draft, unquote(from), unquote(to))

        refute answered =~ ~r/^ *resolve!/m

        File.write!(path, answered)

        assert_builds(migrations, path, current, opts)
      end
    end

    @tag :database
    test "writes nil and [] for old tabs where the option takes them" do
      opts = opts!("old_values_empty")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Comment

           create_entity_type MyApp.Task do
             add_attribute :note, :string, optional: true
             add_relationship :owner, MyApp.User, optional: true
             add_relationship :tags, [MyApp.User]
           end
           """}
        ])

      current = model(%{MyApp.Task => %{}, MyApp.User => %{}})

      assert {:ok, path, [_first, _second, _third, _fourth]} =
               amend(migrations, nil, current, opts)

      answered =
        path
        |> File.read!()
        |> answer_deletes(-2)

      for line <- [
            "    delete_attribute :note, old_clients_get: nil\n",
            "    delete_relationship :owner, old_clients_get: nil\n",
            "    delete_relationship :tags, old_clients_get: []\n",
            "  delete_entity_type MyApp.Comment, old_clients_get: []\n"
          ],
          do: assert(answered =~ line)

      refute answered =~ ~r/^ *resolve!/m

      File.write!(path, answered)

      assert_builds(migrations, path, current, opts)
    end

    @tag :database
    test "writes a delete of a server_only attribute as a plain op" do
      opts = opts!("server_only_delete")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :secret, :string, server_only: true
           end
           """}
        ])

      current = model(%{MyApp.Task => %{}})

      assert {:ok, path, []} = amend(migrations, nil, current, opts)

      expected = """
      update_entity_type MyApp.Task do
        delete_attribute :secret
      end
      """

      assert File.read!(path) == module_text(draft_module(opts), expected)

      assert_builds(migrations, path, current, opts)
    end

    # The members of MyApp.Task before and after, and the lines of its block.
    for {label, old_members, new_entry, lines} <- [
          {"a new enum value", "add_attribute :status, :enum, values: [:open, :done]",
           %{attributes: [{:status, :enum, [values: [:open, :review, :done]]}]},
           """
           # Tabs opened before the deploy don't know the values added to :status, so rows holding one
           # are missing there.
           # To show those rows with an older value, give add_enum_value old_clients_get: :older_value
           # before the migration is applied.
           add_enum_value :status, :review, after: :open
           """},
          {"several new enum values, once for each attribute",
           """
           add_attribute :level, :enum, values: [:low]
           add_attribute :status, :enum, values: [:open, :done]
           """,
           %{
             attributes: [
               {:level, :enum, [values: [:low, :high]]},
               {:status, :enum, [values: [:new, :open, :review, :done]]}
             ]
           },
           """
           # Tabs opened before the deploy don't know the values added to :level, so rows holding one are
           # missing there.
           # To show those rows with an older value, give add_enum_value old_clients_get: :older_value
           # before the migration is applied.
           add_enum_value :level, :high, after: :low

           # Tabs opened before the deploy don't know the values added to :status, so rows holding one
           # are missing there.
           # To show those rows with an older value, give add_enum_value old_clients_get: :older_value
           # before the migration is applied.
           add_enum_value :status, :new, before: :open
           add_enum_value :status, :review, after: :open
           """},
          {"a type change some values don't cast back from", "add_attribute :rating, :integer",
           %{attributes: [{:rating, :float, []}]},
           """
           # Tabs opened before the deploy read :rating as :integer, so rows with a value that doesn't
           # fit it are missing there.
           # To show another value there, in the rows whose value fits too, give the type change of
           # :rating old_clients_get: <value or expression> before the migration is applied. Rows it has
           # no value for are missing there then.
           update_attribute :rating, type: :float
           """},
          {"a type change some values don't cast back from, turning the attribute optional",
           "add_attribute :rating, :integer",
           %{attributes: [{:rating, :float, [optional: true]}]},
           """
           # Tabs opened before the deploy read :rating as :integer, so rows with none or with a value
           # that doesn't fit it are missing there.
           # To show another value there, in the rows whose value fits too, give the type change of
           # :rating old_clients_get: <value or expression> before the migration is applied. Rows it has
           # no value for are missing there then.
           update_attribute :rating, optional: true, type: :float
           """},
          {"a type change no value casts back from", "add_attribute :due, :date",
           %{attributes: [{:due, :string, []}]},
           """
           # Tabs opened before the deploy read :due as :date, which :string can't be turned back into,
           # so they ask the user to reload.
           # To keep them working with another value, give the type change of :due old_clients_get:
           # <value or expression> before the migration is applied. Rows it has no value for are missing
           # there then.
           update_attribute :due, type: :string
           """},
          {"a type change every value casts back from", "add_attribute :rating, :string",
           %{attributes: [{:rating, :integer, []}]}, "update_attribute :rating, type: :integer"},
          {"a type change every value casts back from, turning the attribute optional",
           "add_attribute :rating, :string",
           %{attributes: [{:rating, :integer, [optional: true]}]},
           """
           # Tabs opened before the deploy expect a value in :rating, so rows with none are missing
           # there.
           # To show one there, write optional: true as an op of its own below the type change, with
           # old_clients_get: <value or expression>, before the migration is applied.
           update_attribute :rating, optional: true, type: :integer
           """},
          {"an attribute turned optional", "add_attribute :title, :string",
           %{attributes: [{:title, :string, [optional: true]}]},
           """
           # Tabs opened before the deploy expect a value in :title, so rows with none are missing there.
           # To show one there, give update_attribute old_clients_get: <value or expression> before the
           # migration is applied.
           update_attribute :title, optional: true
           """},
          {"a to-one turned optional", "add_relationship :owner, MyApp.User",
           %{relationships: [{:owner, MyApp.User, [optional: true]}]},
           """
           # Tabs opened before the deploy expect a value in :owner, so rows with none are missing there.
           # To show one there, give update_relationship old_clients_get: <entity or id> before the
           # migration is applied.
           update_relationship :owner, optional: true
           """},
          {"a required to-one turned to-many", "add_relationship :owner, MyApp.User",
           %{relationships: [{:owner, [MyApp.User], []}]},
           """
           # Tabs opened before the deploy read :owner as a to-one, so rows with several or with none are
           # missing there.
           # To show one of several there, give update_relationship old_clients_get: <entity or id>
           # before the migration is applied.
           update_relationship :owner, type: [MyApp.User]
           """},
          {"an optional to-one turned to-many",
           "add_relationship :owner, MyApp.User, optional: true",
           %{relationships: [{:owner, [MyApp.User], [optional: true]}]},
           """
           # Tabs opened before the deploy read :owner as a to-one, so rows with several are missing
           # there.
           # To show one of several there, give update_relationship old_clients_get: <entity or id>
           # before the migration is applied.
           update_relationship :owner, type: [MyApp.User]
           """},
          {"a to-one pointing at another type", "add_relationship :owner, MyApp.User",
           %{relationships: [{:owner, MyApp.Team, []}]},
           """
           # The rows keep the ids they hold in :owner, so this works only when :owner is empty or each
           # id is also a MyApp.Team's - otherwise the migration is refused.
           # To give each row a MyApp.Team instead, write delete_relationship :owner and add_relationship
           # :owner, MyApp.Team, backfill: <entity or id> in place of this line.
           update_relationship :owner, type: MyApp.Team
           """},
          {"a to-many turned optional", "add_relationship :owners, [MyApp.User]",
           %{relationships: [{:owners, [MyApp.User], [optional: true]}]},
           "update_relationship :owners, optional: true"},
          {"a new value of a server_only enum",
           "add_attribute :status, :enum, values: [:open], server_only: true",
           %{attributes: [{:status, :enum, [values: [:open, :done], server_only: true]}]},
           "add_enum_value :status, :done, after: :open"},
          {"a new value of an enum that was server_only",
           "add_attribute :status, :enum, values: [:open], server_only: true",
           %{attributes: [{:status, :enum, [values: [:open, :done]]}]},
           """
           update_attribute :status, server_only: false
           add_enum_value :status, :done, after: :open
           """},
          {"a new value of an enum turned server_only",
           "add_attribute :status, :enum, values: [:open]",
           %{attributes: [{:status, :enum, [values: [:open, :done], server_only: true]}]},
           """
           update_attribute :status, server_only: true
           add_enum_value :status, :done, after: :open
           """},
          {"a server_only attribute turned optional",
           "add_attribute :secret, :string, server_only: true",
           %{attributes: [{:secret, :string, [optional: true, server_only: true]}]},
           "update_attribute :secret, optional: true"},
          {"an attribute turned server_only and optional", "add_attribute :secret, :string",
           %{attributes: [{:secret, :string, [optional: true, server_only: true]}]},
           "update_attribute :secret, optional: true, server_only: true"}
        ] do
      @tag :database
      test "writes what old tabs miss above the op: #{label}" do
        opts = opts!("old_tabs_miss")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.Team
             create_entity_type MyApp.User

             create_entity_type MyApp.Task do
               #{unquote(old_members)}
             end
             """}
          ])

        current =
          model(%{
            MyApp.Task => unquote(Macro.escape(new_entry)),
            MyApp.Team => %{},
            MyApp.User => %{}
          })

        assert {:ok, path, []} = amend(migrations, nil, current, opts)

        body =
          unquote(lines)
          |> normalize_newlines()
          |> String.trim_trailing()
          |> String.replace(~r/^(?=.)/m, "  ")

        assert File.read!(path) ==
                 module_text(
                   draft_module(opts),
                   "update_entity_type MyApp.Task do\n#{body}\nend"
                 )

        assert_builds(migrations, path, current, opts)
      end
    end

    @tag :database
    test "offers old_clients_get where the written ops take it" do
      opts = opts!("old_tabs_answered")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Task do
             add_attribute :due, :date
             add_attribute :rating, :string
             add_attribute :score, :integer
             add_attribute :status, :enum, values: [:open]
             add_relationship :creator, MyApp.User
             add_relationship :owner, MyApp.User
             add_relationship :reviewer, MyApp.User
           end
           """}
        ])

      current =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:due, :string, []},
              {:rating, :integer, [optional: true]},
              {:score, :float, [optional: true]},
              {:status, :enum, [values: [:open, :done]]}
            ],
            relationships: [
              {:creator, MyApp.User, []},
              {:owner, [MyApp.User], []},
              {:reviewer, MyApp.User, [optional: true]}
            ]
          },
          MyApp.User => %{}
        })

      assert {:ok, path, []} = amend(migrations, nil, current, opts)

      answers = [
        {"update_attribute :due, type: :string", ", old_clients_get: ^~D[2026-08-13]"},
        {"update_attribute :rating, optional: true, type: :integer",
         "\n    update_attribute :rating, optional: true, old_clients_get: 0"},
        {"update_attribute :score, optional: true, type: :float", ", old_clients_get: 0"},
        {"add_enum_value :status, :done, after: :open", ", old_clients_get: :open"},
        {"update_relationship :owner, type: [MyApp.User]", ", old_clients_get: creator"},
        {"update_relationship :reviewer, optional: true", ", old_clients_get: creator_id"}
      ]

      written = File.read!(path)

      answered =
        Enum.reduce(answers, written, fn {line, answer}, text ->
          assert text =~ line

          # The one answered by an op of its own.
          kept = if answer =~ "\n", do: String.replace(line, ", optional: true", ""), else: line

          String.replace(text, line, kept <> answer)
        end)

      File.write!(path, answered)

      draft = assert_builds(migrations, path, current, opts)

      old_model = Enum.reduce(migrations, Model.empty(), &Model.fold(&2, &1.ops))

      assert {:ok, _lens} = Lens.build(old_model, draft.ops)
    end

    for {label, new_relationship, lines} <- [
          {"turned optional", {:owner, MyApp.Account, [optional: true]},
           """
               # If MyApp.Account is MyApp.User renamed:
               # Tabs opened before the deploy expect a value in :owner, so rows with none are missing there.
               # To show one there, give update_relationship old_clients_get: <entity or id> before the
               # migration is applied.
               update_relationship :owner, optional: true, type: MyApp.Account
           """},
          {"turned to-many", {:owner, [MyApp.Account], []},
           """
               # If MyApp.Account is MyApp.User renamed:
               # Tabs opened before the deploy read :owner as a to-one, so rows with several or with none are
               # missing there.
               # To show one of several there, give update_relationship old_clients_get: <entity or id>
               # before the migration is applied.
               update_relationship :owner, type: [MyApp.Account]
           """}
        ] do
      @tag :database
      test "writes what old tabs miss with a to-one #{label} as its type can be renamed" do
        opts = opts!("old_tabs_renamed_target")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.User

             create_entity_type MyApp.Task do
               add_relationship :creator, MyApp.User
               add_relationship :owner, MyApp.User
             end
             """}
          ])

        current =
          model(%{
            MyApp.Account => %{},
            MyApp.Task => %{
              relationships: [
                {:creator, MyApp.Account, []},
                unquote(Macro.escape(new_relationship))
              ]
            }
          })

        assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

        written =
          path
          |> File.read!()
          |> drop_kept_id_notes()

        lines = normalize_newlines(unquote(lines))

        assert written =~ lines

        # The to-one that only points at the renamed type has no note on old tabs.
        assert written =~ "do\n    update_relationship :creator, type: MyApp.Account\n"

        answered =
          written
          |> String.replace(~r/^ *resolve! .*$/m, "rename_entity_type MyApp.User, MyApp.Account")
          |> String.replace(lines, String.trim_trailing(lines) <> ", old_clients_get: creator\n")

        File.write!(path, answered)

        draft = assert_builds(migrations, path, current, opts)

        old_model = Enum.reduce(migrations, Model.empty(), &Model.fold(&2, &1.ops))

        assert {:ok, _lens} = Lens.build(old_model, draft.ops)
      end
    end

    test "writes nothing about old tabs for a to-one turned to-many of another type they know" do
      opts = opts!("old_tabs_other_target")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Account
           create_entity_type MyApp.User

           create_entity_type MyApp.Task do
             add_relationship :owner, MyApp.User
           end
           """}
        ])

      # The old type is gone, but the other one was there before, so it isn't the old one renamed.
      current =
        model(%{
          MyApp.Account => %{},
          MyApp.Task => %{relationships: [{:owner, [MyApp.Account], []}]}
        })

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      assert path
             |> File.read!()
             |> drop_kept_id_notes() =~
               "update_entity_type MyApp.Task do\n    update_relationship :owner, type: [MyApp.Account]\n"
    end

    test "writes what old tabs miss in the question about a type change" do
      opts = opts!("old_tabs_fill")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :rating, :integer, optional: true
             add_attribute :title, :string, optional: true
           end
           """}
        ])

      current =
        model(%{MyApp.Task => %{attributes: [{:rating, :float, []}, {:title, :string, []}]}})

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      assert File.read!(path) =~
               normalize_newlines("""
                   #   keep optional: true on :title in the entity type  - no op, the nils stay
                   # Tabs opened before the deploy read :rating as :integer, so rows with a value that doesn't
                   # fit it are missing there.
                   # To show another value there, in the rows whose value fits too, give the type change of
                   # :rating old_clients_get: <value or expression> before the migration is applied.
                   resolve! :fill, attributes: [:rating, :title]
               """)
    end

    test "writes what old tabs miss in the question about an enum's values" do
      opts = opts!("old_tabs_enum_question")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :status, :enum, values: [:open, :done]
           end
           """}
        ])

      current =
        model(%{MyApp.Task => %{attributes: [{:status, :enum, [values: [:open, :completed]]}]}})

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      assert File.read!(path) =~
               normalize_newlines("""
                   #   add_enum_value :attr, :value, opts         - before:/after: place it in the order
                   # Tabs opened before the deploy don't know the values added to :status, so rows holding one
                   # are missing there.
                   # To show those rows with an older value, give add_enum_value old_clients_get: :older_value
                   # before the migration is applied.
                   # Looks likely: rename_enum_value :status, :done, :completed
               """)
    end

    test "writes where an older value goes when the enum keeps none of its values" do
      opts = opts!("old_tabs_enum_replaced")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :status, :enum, values: [:draft, :ready]
           end
           """}
        ])

      current =
        model(%{MyApp.Task => %{attributes: [{:status, :enum, [values: [:live, :gone]]}]}})

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      assert File.read!(path) =~
               "give add_enum_value old_clients_get: :older_value\n    # before the migration is " <>
                 "applied, and write it above the delete_enum_value of that value."
    end

    @tag :database
    test "writes nothing about old tabs for a job's framework fields" do
      opts = opts!("old_tabs_job")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type #{inspect(JobModule1)} do
             add_attribute :error, :string
             add_attribute :status, :enum, values: [:queued]
           end
           """}
        ])

      current =
        model(%{
          JobModule1 => %{
            attributes: [
              {:error, :string, [optional: true]},
              {:status, :enum, [values: [:queued, :running]]}
            ]
          }
        })

      assert {:ok, path, []} = amend(migrations, nil, current, opts)

      refute File.read!(path) =~ "#"

      assert_builds(migrations, path, current, opts)
    end

    @tag :database
    test "writes nothing about old tabs when the user entity type changes, which they reload for" do
      opts = opts!("old_tabs_user_entity_type")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User do
             add_attribute :name, :string
           end
           """}
        ])

      current = %{
        model(%{MyApp.User => %{attributes: [{:name, :string, [optional: true]}]}})
        | user_entity_type: MyApp.User
      }

      assert {:ok, path, []} = amend(migrations, nil, current, opts)

      refute File.read!(path) =~ "#"

      assert_builds(migrations, path, current, opts)
    end

    for {label, old_relationship, new_relationship, lines} <- [
          {"an optional to-one", "add_relationship :owner, MyApp.User, optional: true",
           {:owner, MyApp.Team, [optional: true]},
           """
           # The rows keep the ids they hold in :owner, so this works only when :owner is empty or each
           # id is also a MyApp.Team's - otherwise the migration is refused.
           # To drop the values instead, write delete_relationship :owner and add_relationship :owner,
           # MyApp.Team, optional: true in place of this line.
           update_relationship :owner, type: MyApp.Team
           """},
          {"a required to-one", "add_relationship :owner, MyApp.User", {:owner, MyApp.Team, []},
           """
           # The rows keep the ids they hold in :owner, so this works only when :owner is empty or each
           # id is also a MyApp.Team's - otherwise the migration is refused.
           # To give each row a MyApp.Team instead, write delete_relationship :owner and add_relationship
           # :owner, MyApp.Team, backfill: <entity or id> in place of this line.
           update_relationship :owner, type: MyApp.Team
           """},
          {"a to-many", "add_relationship :owners, [MyApp.User]", {:owners, [MyApp.Team], []},
           """
           # The rows keep the ids they hold in :owners, so this works only when :owners is empty or each
           # id is also a MyApp.Team's - otherwise the migration is refused.
           # To drop the links instead, write delete_relationship :owners and add_relationship :owners,
           # [MyApp.Team] in place of this line.
           update_relationship :owners, type: [MyApp.Team]
           """},
          {"a to-one turned to-many of another type", "add_relationship :owner, MyApp.User",
           {:owner, [MyApp.Team], []},
           """
           # The rows keep the ids they hold in :owner, so this works only when :owner is empty or each
           # id is also a MyApp.Team's - otherwise the migration is refused.
           # To drop the values instead, write delete_relationship :owner and add_relationship :owner,
           # [MyApp.Team] in place of this line.
           update_relationship :owner, type: [MyApp.Team]
           """}
        ] do
      test "writes what a change of target does to the stored ids above the op: #{label}" do
        opts = opts!("kept_ids")

        migrations =
          history([
            {"20260813091521000",
             """
             create_entity_type MyApp.Team
             create_entity_type MyApp.User

             create_entity_type MyApp.Task do
               #{unquote(old_relationship)}
             end
             """}
          ])

        current =
          model(%{
            MyApp.Task => %{relationships: [unquote(Macro.escape(new_relationship))]},
            MyApp.Team => %{},
            MyApp.User => %{}
          })

        assert {:ok, path, []} = amend(migrations, nil, current, opts)

        body =
          unquote(lines)
          |> normalize_newlines()
          |> String.trim_trailing()
          |> String.replace(~r/^(?=.)/m, "  ")

        assert File.read!(path) ==
                 module_text(
                   draft_module(opts),
                   "update_entity_type MyApp.Task do\n#{body}\nend"
                 )
      end
    end

    test "writes what a change of target does to the stored ids in the question about filling it" do
      opts = opts!("kept_ids_fill")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Team
           create_entity_type MyApp.User

           create_entity_type MyApp.Task do
             add_relationship :owner, MyApp.User, optional: true
           end
           """}
        ])

      current =
        model(%{
          MyApp.Task => %{relationships: [{:owner, MyApp.Team, []}]},
          MyApp.Team => %{},
          MyApp.User => %{}
        })

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      assert File.read!(path) =~
               normalize_newlines("""
                   # The rows keep the ids they hold in :owner, so this works only when :owner is empty or each
                   # id is also a MyApp.Team's - otherwise the migration is refused.
                   # To give each row a MyApp.Team instead, write delete_relationship :owner and add_relationship
                   # :owner, MyApp.Team, backfill: <entity or id> in place of this line.
                   resolve! :fill, attributes: [:owner]
               """)
    end

    test "writes what a change of target does to the stored ids above what old tabs miss" do
      opts = opts!("kept_ids_old_tabs")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Task do
             add_relationship :owner, MyApp.User
           end
           """}
        ])

      current =
        model(%{
          MyApp.Account => %{},
          MyApp.Task => %{relationships: [{:owner, MyApp.Account, [optional: true]}]}
        })

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      assert File.read!(path) =~
               normalize_newlines("""
                   # If MyApp.Account isn't MyApp.User renamed:
                   # The rows keep the ids they hold in :owner, so this works only when :owner is empty or each
                   # id is also a MyApp.Account's - otherwise the migration is refused.
                   # To drop the values instead, write delete_relationship :owner and add_relationship :owner,
                   # MyApp.Account, optional: true in place of this line.
                   # If MyApp.Account is MyApp.User renamed:
                   # Tabs opened before the deploy expect a value in :owner, so rows with none are missing there.
               """)
    end

    test "writes nothing about the stored ids for a change of target of what the draft created" do
      opts = opts!("kept_ids_draft_born")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Team
           create_entity_type MyApp.User
           create_entity_type MyApp.Task
           """}
        ])

      {_path, draft} =
        write_draft(opts, """
        update_entity_type MyApp.Task do
          add_relationship :owner, MyApp.User, optional: true
        end
        """)

      current =
        model(%{
          MyApp.Task => %{relationships: [{:owner, MyApp.Team, [optional: true]}]},
          MyApp.Team => %{},
          MyApp.User => %{}
        })

      assert {:ok, path, []} = amend(migrations, draft, current, opts)

      written = File.read!(path)

      assert written =~ "update_relationship :owner, type: MyApp.Team"
      refute written =~ "#"
    end

    test "writes nothing about the stored ids for a to-many turned to-one, which is refused anyway" do
      opts = opts!("kept_ids_narrowed")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Team
           create_entity_type MyApp.User

           create_entity_type MyApp.Task do
             add_relationship :owner, [MyApp.User]
           end
           """}
        ])

      current =
        model(%{
          MyApp.Task => %{relationships: [{:owner, MyApp.Team, [optional: true]}]},
          MyApp.Team => %{},
          MyApp.User => %{}
        })

      assert {:ok, path, _lines} = amend(migrations, nil, current, opts)

      written = File.read!(path)

      assert written =~ "update_relationship :owner"
      refute written =~ "The rows keep the ids"
    end

    test "writes nothing about the stored ids for a to-one turned to-many of its type" do
      opts = opts!("kept_ids_widened")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.User

           create_entity_type MyApp.Task do
             add_relationship :owner, MyApp.User
           end
           """}
        ])

      current =
        model(%{
          MyApp.Task => %{relationships: [{:owner, [MyApp.User], []}]},
          MyApp.User => %{}
        })

      assert {:ok, path, []} = amend(migrations, nil, current, opts)

      written = File.read!(path)

      assert written =~ "update_relationship :owner, type: [MyApp.User]"
      refute written =~ "The rows keep the ids"
    end

    test "writes the jobs to delete above a job's actor when the user entity type changes" do
      opts = opts!("kept_ids_job_actor")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Account
           create_entity_type MyApp.Member
           set_user_entity_type MyApp.Account

           create_entity_type #{inspect(JobModule1)} do
             add_relationship :actor, MyApp.Account, optional: true
           end
           """}
        ])

      current = %{
        model(%{
          JobModule1 => %{relationships: [{:actor, MyApp.Member, [optional: true]}]},
          MyApp.Account => %{},
          MyApp.Member => %{}
        })
        | user_entity_type: MyApp.Member
      }

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      written = File.read!(path)

      assert written =~
               normalize_newlines("""
                   # Jobs keep the user they act as, so this is refused while a
                   # #{inspect(JobModule1)} acts as a MyApp.Account whose id no MyApp.Member has -
                   # delete those jobs before this migration runs.
                   update_relationship :actor, type: MyApp.Member
               """)

      refute written =~ "The rows keep the ids"
    end

    test "writes a job's actor note as conditional when the user entity type may be renamed" do
      opts = opts!("kept_ids_job_actor_rename")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Account do
             add_attribute :name, :string
           end

           set_user_entity_type MyApp.Account

           create_entity_type #{inspect(JobModule1)} do
             add_relationship :actor, MyApp.Account, optional: true
           end
           """}
        ])

      current = %{
        model(%{
          JobModule1 => %{relationships: [{:actor, MyApp.Member, [optional: true]}]},
          MyApp.Member => %{attributes: [{:name, :string, []}]}
        })
        | user_entity_type: MyApp.Member
      }

      assert {:ok, path, [_line_1, _line_2]} = amend(migrations, nil, current, opts)

      written = File.read!(path)

      assert written =~
               normalize_newlines("""
                   # If MyApp.Member isn't MyApp.Account renamed:
                   # Jobs keep the user they act as, so this is refused while a
               """)
    end

    test "formats the file with the given formatter" do
      opts =
        "formatter"
        |> opts!()
        |> Keyword.put(:format, &(&1 <> "# formatted\n"))

      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      assert {:ok, path, []} = amend([], nil, current, opts)

      # Normalized: the given formatter is the only one, and on Windows the generator's own
      # source carries CRLF line endings that a real formatter would turn into LF.
      assert path
             |> File.read!()
             |> normalize_newlines()
             |> String.ends_with?("end\n# formatted\n")
    end

    test "returns the line of the question it writes" do
      opts = opts!("draft_count")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :name, :string
           end
           """}
        ])

      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      assert {:ok, path, [line]} = amend(migrations, nil, current, opts)

      assert path
             |> File.read!()
             |> String.split("\n")
             |> Enum.at(line - 1)
             |> String.contains?("resolve! :attributes")
    end

    test "wraps the comments it writes at the project's line length" do
      formatter_opts = [line_length: 80, locals_without_parens: Migration.locals_without_parens()]

      format = fn text ->
        IO.iodata_to_binary([Code.format_string!(text, formatter_opts), "\n"])
      end

      opts =
        "wraps_at_project_line_length"
        |> opts!()
        |> Keyword.merge(format: format, formatter_opts: formatter_opts)

      {migrations, current} = long_comments_case()

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      written = File.read!(path)

      assert written =~ "# Tabs opened before the deploy don't know the values added to :level"
      assert written =~ "old_clients_get: <value or expression>  - the\n"
      assert lines_over(written, 80) == []
      assert format.(written) == written
    end

    test "wraps the comments it writes at 98 without the project's line length" do
      opts = opts!("wraps_at_default_line_length")
      {migrations, current} = long_comments_case()

      assert {:ok, path, [_line]} = amend(migrations, nil, current, opts)

      written = File.read!(path)

      assert written =~ "old_clients_get: <value or expression>  - the same"
      assert lines_over(written, 98) == []
      assert lines_over(written, 80) != []
    end

    test "wraps the sections it writes into a draft and leaves the draft's own comments as they are" do
      opts =
        "wraps_written_sections"
        |> opts!()
        |> Keyword.put(:formatter_opts, line_length: 98)

      path = Path.join(opts[:dir], "draft.ex")
      {migrations, current} = long_comments_case()

      hand_written =
        "  # A hand-written note about the level of a task, written well past the line length of " <>
          "the project."

      File.write!(
        path,
        normalize_newlines("""
        defmodule #{inspect(draft_module(opts))} do
          use Hologram.Migration

        #{hand_written}
          update_entity_type MyApp.Task do
            add_enum_value :level, :high, after: :low
          end
        end
        """)
      )

      draft = compile_draft(path)

      assert {:ok, ^path, [_line]} = amend(migrations, draft, current, opts)

      written = File.read!(path)

      assert written =~ hand_written <> "\n"
      assert written =~ "old_clients_get: <value or expression>  - the same"
      assert lines_over(written, 98) == [hand_written]
    end

    @tag :database
    test "does nothing when the history already produces the model" do
      opts = opts!("nothing_to_do")

      migrations =
        history([
          {"20260813091521000",
           """
           create_entity_type MyApp.Task do
             add_attribute :title, :string
           end
           """}
        ])

      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      assert amend(migrations, nil, current, opts) == :nothing_to_do
      assert File.ls!(opts[:dir]) == []

      ShadowVerifier.verify!(migrations, current)
    end

    @tag :database
    test "writes an option's regex with the modifiers it was declared with" do
      opts = opts!("regex_option")

      current =
        model(%{
          MyApp.Task => %{attributes: [{:title, :string, [format: {:regex, "^a", [:caseless]}]}]}
        })

      assert {:ok, path, []} = amend([], nil, current, opts)

      expected = """
      create_entity_type MyApp.Task do
        add_attribute :title, :string, format: ~r/^a/i
      end
      """

      assert File.read!(path) == module_text(draft_module(opts), expected)

      assert_builds([], path, current, opts)
    end

    @tag :database
    test "the history it writes for a model holding a regex produces that model" do
      opts = opts!("regex_round_trip")

      current =
        model(%{MyApp.Task => %{attributes: [{:title, :string, [format: {:regex, "^a", []}]}]}})

      assert {:ok, path, []} = amend([], nil, current, opts)

      draft = assert_builds([], path, current, opts)
      replayed = Model.fold(Model.empty(), draft.ops)

      assert replayed == current
    end
  end

  describe "ask_backfill/3" do
    test "offers production's value when its backfill leaves production's rows as they are" do
      opts = opts!("ask_backfill_production")
      {path, body, draft} = write_city_draft(opts, [~s(update_attribute :city, default: "Paris")])

      question = %{
        entity_type: MyApp.Address,
        member: {:attribute, :city},
        op: %{op: :add_attribute, name: :city, line: 7},
        lines: [11],
        dev: "Rome",
        dev_held: {:value, "Rome"},
        production: {:value, "Paris"},
        production_backfill?: true
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [23]}

      expected =
        body <>
          """

          update_entity_type MyApp.Address do
            # RESOLVE: MyApp.Address rows that existed before this draft hold "Rome" for :city in the dev
            # database, but the finalized migration would give them "Paris": production applies line 11
            # together with the add_attribute :city line (line 7), while the dev database applied it on
            # its own.
            # Add one of these to the add_attribute :city line, then delete the resolve! line:
            #   backfill: "Rome"   - the rows keep what the dev database gave them
            #   backfill: "Paris"  - then run mix holo.db.reset, so the dev database gives them "Paris"
            #                        too
            resolve! :backfill, attribute: :city
          end
          """

      assert File.read!(path) == module_text(draft_module(opts), expected)
    end

    test "offers resetting the dev database when no backfill gives production's values" do
      opts = opts!("ask_backfill_reset")

      {path, body, draft} =
        write_city_draft(opts, [
          ~s(update_attribute :city, default: "Paris"),
          "update_attribute :city, optional: true"
        ])

      question = %{
        entity_type: MyApp.Address,
        member: {:attribute, :city},
        op: %{op: :add_attribute, name: :city, line: 7},
        lines: [12, 11],
        dev: "Rome",
        dev_held: {:value, "Rome"},
        production: {:value, nil},
        production_backfill?: false
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [24]}

      expected =
        body <>
          """

          update_entity_type MyApp.Address do
            # RESOLVE: MyApp.Address rows that existed before this draft hold "Rome" for :city in the dev
            # database, but the finalized migration would leave them empty: production applies lines 11-12
            # together with the add_attribute :city line (line 7), while the dev database applied them on
            # their own.
            # Add this to the add_attribute :city line, then delete the resolve! line:
            #   backfill: "Rome"  - the rows keep what the dev database gave them
            # Or delete the resolve! line and run mix holo.db.reset, so the dev database gives them what
            # the finalized migration would.
            resolve! :backfill, attribute: :city
          end
          """

      assert File.read!(path) == module_text(draft_module(opts), expected)
    end

    test "says the rows that were empty hold the value and the others keep their own" do
      opts = opts!("ask_backfill_nils")

      {path, _body, draft} =
        write_city_draft(opts, [
          ~s(update_attribute :city, default: "Paris"),
          "update_attribute :city, optional: true"
        ])

      question = %{
        entity_type: MyApp.Address,
        member: {:attribute, :city},
        op: %{op: :add_attribute, name: :city, line: 7},
        lines: [12, 11],
        dev: "Rome",
        dev_held: {:nils, "Rome"},
        production: :other,
        production_backfill?: false
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [24]}

      assert File.read!(path) =~
               ~s(# RESOLVE: MyApp.Address rows that existed before this draft hold "Rome" for :city in the dev\n) <>
                 "    # database where it was empty, and their own values otherwise, but the finalized migration\n" <>
                 "    # would give them other values: production applies lines 11-12"
    end

    test "says the rows hold the values dev's runs gave them when they depend on the row" do
      opts = opts!("ask_backfill_held_other")

      {path, _body, draft} =
        write_city_draft(opts, [
          ~s(update_attribute :city, default: "Paris"),
          "update_attribute :city, optional: true"
        ])

      question = %{
        entity_type: MyApp.Address,
        member: {:attribute, :city},
        op: %{op: :add_attribute, name: :city, line: 7},
        lines: [12, 11],
        dev: "Rome",
        dev_held: :other,
        production: :other,
        production_backfill?: false
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [24]}

      assert File.read!(path) =~
               "# RESOLVE: MyApp.Address rows that existed before this draft hold the values dev's runs gave\n" <>
                 "    # them for :city in the dev database, but the finalized migration would give them other\n" <>
                 "    # values:"
    end

    test "offers a backfill of another value, with no reset alone, when production would refuse the rows" do
      opts = opts!("ask_backfill_refused")
      {path, body, draft} = write_city_draft(opts, ["update_attribute :city, default: nil"])

      question = %{
        entity_type: MyApp.Address,
        member: {:attribute, :city},
        op: %{op: :add_attribute, name: :city, line: 7},
        lines: [11],
        dev: "Rome",
        dev_held: {:value, "Rome"},
        production: :refused,
        production_backfill?: false
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [22]}

      expected =
        body <>
          """

          update_entity_type MyApp.Address do
            # RESOLVE: MyApp.Address rows that existed before this draft hold "Rome" for :city in the dev
            # database, but the finalized migration would refuse them: production applies line 11 together
            # with the add_attribute :city line (line 7), while the dev database applied it on its own.
            # To keep "Rome": add backfill: "Rome" to the add_attribute :city line, then delete the
            # resolve! line.
            # To give them another value: add backfill: with that value instead, delete the resolve! line,
            # and run mix holo.db.reset.
            resolve! :backfill, attribute: :city
          end
          """

      assert File.read!(path) == module_text(draft_module(opts), expected)
    end

    test "offers no reset and names the other members whose rows production would refuse" do
      opts = opts!("ask_backfill_refused_elsewhere")
      {path, body, draft} = write_city_draft(opts, ["update_attribute :city, default: nil"])

      question = %{
        entity_type: MyApp.Address,
        member: {:attribute, :city},
        op: %{op: :add_attribute, name: :city, line: 7},
        lines: [11],
        dev: "Rome",
        dev_held: {:value, "Rome"},
        production: :refused,
        production_backfill?: false,
        refused_elsewhere: [{MyApp.Address, :zip}, {MyApp.Place, :code}, {MyApp.Address, "note"}]
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [23]}

      expected =
        body <>
          """

          update_entity_type MyApp.Address do
            # RESOLVE: MyApp.Address rows that existed before this draft hold "Rome" for :city in the dev
            # database, but the finalized migration would refuse them: production applies line 11 together
            # with the add_attribute :city line (line 7), while the dev database applied it on its own.
            # Add this to the add_attribute :city line, then delete the resolve! line:
            #   backfill: "Rome"  - the rows keep what the dev database gave them
            # No reset is offered: the finalized migration would also refuse MyApp.Address rows over :zip,
            # "note" column and MyApp.Place rows over :code, which a reset would hide. A later run reports
            # it.
            resolve! :backfill, attribute: :city
          end
          """

      assert File.read!(path) == module_text(draft_module(opts), expected)
    end

    test "names in the fact the value the rows hold after a later line cast the column" do
      opts = opts!("ask_backfill_cast")

      body = """
      update_entity_type MyApp.Address do
        add_attribute :rank, :integer, default: 1
      end

      update_entity_type MyApp.Address do
        update_attribute :rank, type: :string, default: "x"
      end
      """

      {path, draft} = write_draft(opts, body)

      question = %{
        entity_type: MyApp.Address,
        member: {:attribute, :rank},
        op: %{op: :add_attribute, name: :rank, line: 7},
        lines: [11],
        dev: 1,
        dev_held: {:value, "1"},
        production: {:value, "x"},
        production_backfill?: false
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [23]}

      expected =
        body <>
          """

          update_entity_type MyApp.Address do
            # RESOLVE: MyApp.Address rows that existed before this draft hold "1" for :rank in the dev
            # database, but the finalized migration would give them "x": production applies line 11
            # together with the add_attribute :rank line (line 7), while the dev database applied it on
            # its own.
            # Add this to the add_attribute :rank line, then delete the resolve! line:
            #   backfill: 1  - the rows keep what the dev database gave them
            # Or delete the resolve! line and run mix holo.db.reset, so the dev database gives them what
            # the finalized migration would.
            resolve! :backfill, attribute: :rank
          end
          """

      assert File.read!(path) == module_text(draft_module(opts), expected)
    end

    test "pins a date in the backfill answers, so that each compiles" do
      opts = opts!("ask_backfill_date")

      body = """
      update_entity_type MyApp.Address do
        add_attribute :due, :date, default: ~D[2026-08-13]
      end

      update_entity_type MyApp.Address do
        update_attribute :due, default: ~D[2026-09-01]
      end
      """

      {path, draft} = write_draft(opts, body)

      question = %{
        entity_type: MyApp.Address,
        member: {:attribute, :due},
        op: %{op: :add_attribute, name: :due, line: 7},
        lines: [11],
        dev: ~D[2026-08-13],
        dev_held: {:value, ~D[2026-08-13]},
        production: {:value, ~D[2026-09-01]},
        production_backfill?: true
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [23]}

      expected =
        body <>
          """

          update_entity_type MyApp.Address do
            # RESOLVE: MyApp.Address rows that existed before this draft hold ~D[2026-08-13] for :due in
            # the dev database, but the finalized migration would give them ~D[2026-09-01]: production
            # applies line 11 together with the add_attribute :due line (line 7), while the dev database
            # applied it on its own.
            # Add one of these to the add_attribute :due line, then delete the resolve! line:
            #   backfill: ^~D[2026-08-13]  - the rows keep what the dev database gave them
            #   backfill: ^~D[2026-09-01]  - then run mix holo.db.reset, so the dev database gives them
            #                                ~D[2026-09-01] too
            resolve! :backfill, attribute: :due
          end
          """

      assert File.read!(path) == module_text(draft_module(opts), expected)

      for answer <- ["backfill: ^~D[2026-08-13]", "backfill: ^~D[2026-09-01]"] do
        answered =
          String.replace(body, "default: ~D[2026-08-13]", "default: ~D[2026-08-13], #{answer}")

        assert {_path, %{ops: [%{opts: op_opts} | _ops]}} = write_draft(opts, answered)
        assert %Date{} = op_opts[:backfill]
      end
    end

    test "names a to-one in the resolve! line and writes other values for production's" do
      opts = opts!("ask_backfill_relationship")

      # The update_relationship lines are on lines 7 and 11, the add_attributes on lines 15 and 16.
      body = """
      update_entity_type MyApp.Address do
        update_relationship :place, optional: false
      end

      update_entity_type MyApp.Address do
        update_relationship :place, optional: true
      end

      update_entity_type MyApp.Place do
        add_attribute :code, :string
        add_attribute :zip, :string
      end
      """

      {path, draft} = write_draft(opts, body)

      question = %{
        entity_type: MyApp.Address,
        member: {:relationship, :place},
        op: %{op: :update_relationship, name: :place, line: 7},
        lines: [16, 11, 15],
        dev: 5,
        dev_held: {:value, 5},
        production: :other,
        production_backfill?: false
      }

      assert ask_backfill(draft, question, opts) == {:ok, path, [28]}

      expected =
        body <>
          """

          update_entity_type MyApp.Address do
            # RESOLVE: MyApp.Address rows that existed before this draft hold 5 for :place in the dev
            # database, but the finalized migration would give them other values: production applies lines
            # 11, 15-16 together with the update_relationship :place line (line 7), while the dev database
            # applied them on their own.
            # Add this to the update_relationship :place line, then delete the resolve! line:
            #   backfill: 5  - the rows keep what the dev database gave them
            # Or delete the resolve! line and run mix holo.db.reset, so the dev database gives them what
            # the finalized migration would.
            resolve! :backfill, relationship: :place
          end
          """

      assert File.read!(path) == module_text(draft_module(opts), expected)
    end
  end

  describe "render/4" do
    test "renders entity type blocks in alphabetical order after the renames" do
      plan = %{
        ops: [
          %{op: :create_entity_type, entity_type: MyApp.Comment},
          %{op: :add_attribute, entity_type: MyApp.Comment, name: :body, type: :string, opts: []},
          %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch},
          %{op: :rename_attribute, entity_type: MyApp.Task, from: :name, to: :title},
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            type: :integer,
            opts: [optional: true]
          },
          %{op: :delete_entity_type, entity_type: MyApp.Archive}
        ],
        questions: []
      }

      expected = """
      rename_entity_type MyApp.Draft, MyApp.Sketch

      create_entity_type MyApp.Comment do
        add_attribute :body, :string
      end

      update_entity_type MyApp.Task do
        rename_attribute :name, :title
        add_attribute :priority, :integer, optional: true
      end

      delete_entity_type MyApp.Archive
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders the user entity type op after the entity type blocks" do
      plan = %{
        ops: [
          %{op: :create_entity_type, entity_type: MyApp.Account},
          %{
            op: :add_attribute,
            entity_type: MyApp.Account,
            name: :email,
            type: :string,
            opts: []
          },
          %{op: :set_user_entity_type, entity_type: MyApp.Account}
        ],
        questions: []
      }

      expected = """
      create_entity_type MyApp.Account do
        add_attribute :email, :string
      end

      set_user_entity_type MyApp.Account
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders the role grant deletion, the one op carrying parens" do
      plan = %{ops: [%{op: :delete_role_grants}], questions: []}

      expected = """
      delete_role_grants()
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a removed user entity type as nil" do
      plan = %{ops: [%{op: :set_user_entity_type, entity_type: nil}], questions: []}

      expected = """
      set_user_entity_type nil
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a changed user entity type question with both ops the answer needs" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :user_entity_type,
            from: MyApp.User,
            to: MyApp.Account,
            withheld_ops: []
          }
        ]
      }

      expected = """
      # RESOLVE: the user entity type is changing from MyApp.User to MyApp.Account - role grants
      # reference MyApp.User rows, so they cannot follow it.
      # Write both ops, then delete the resolve! line. API:
      #   delete_role_grants()                       - every grant in the store is deleted
      #   set_user_entity_type MyApp.Account         - the store's references follow it
      resolve! :user_entity_type, from: MyApp.User, to: MyApp.Account
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a removed user entity type question as the store's drop" do
      plan = %{
        ops: [],
        questions: [%{kind: :user_entity_type, from: MyApp.User, to: nil, withheld_ops: []}]
      }

      rendered = render(plan, @module)

      assert rendered =~
               "set_user_entity_type nil                   - the role grant store is dropped"

      assert rendered =~ "resolve! :user_entity_type, from: MyApp.User, to: nil"
    end

    test "renders a fill question for a to-one, which takes no default" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Task,
            attributes: [:owner],
            members: [{:add_relationship, :owner, MyApp.User, []}],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      rendered = render(plan, @module)

      assert rendered =~ "#   add_relationship :owner, MyApp.User, backfill: <entity or id>"
      assert rendered =~ "#   add_relationship :owner, MyApp.User, optional: true"
      refute rendered =~ "default:"
    end

    test "renders a tightening question with its answers" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Task,
            attributes: [:title],
            members: [{:update_attribute, :title, [optional: false]}],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Task do
        # RESOLVE: :title is required, and MyApp.Task already holds rows - they need a value.
        # Write the op with one of these, then delete the resolve! line. API:
        #   update_attribute :title, optional: false, backfill: <value or expression>  - the rows
        #                                               holding nil receive it, once, computed from
        #                                               each row when it names the row's fields
        #   update_attribute :title, optional: false, backfill: fn field -> <query words> end  - the
        #                                               same, in one update
        #   update_attribute :title, optional: false, backfill: fn field -> <Elixir> end  - the same,
        #                                               run row by row
        #   update_attribute :title, optional: false  - every row already holds a value - the apply
        #                                               refuses otherwise
        #   keep optional: true on :title in the entity type  - no op, the nils stay
        resolve! :fill, attributes: [:title]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "writes the relaxations of the blocks asking for a fill in blocks above all of them" do
      fill = fn entity, name ->
        %{
          kind: :fill,
          entity_type: entity,
          attributes: [name],
          members: [{:update_attribute, name, [optional: false]}],
          withheld_ops: [],
          freeing_ops: []
        }
      end

      plan = %{
        ops: [
          %{op: :add_attribute, entity_type: MyApp.Beta, name: :note, type: :string, opts: []},
          %{
            op: :update_relationship,
            entity_type: MyApp.Beta,
            name: :a,
            changes: [optional: true]
          }
        ],
        questions: [fill.(MyApp.Alpha, :title), fill.(MyApp.Beta, :rank)]
      }

      [before_questions, alpha_question, beta_question] =
        plan
        |> render(@module)
        |> String.split("# RESOLVE:")

      assert before_questions =~
               "update_entity_type MyApp.Beta do\n    update_relationship :a, optional: true\n  end\n\n" <>
                 "  update_entity_type MyApp.Alpha do"

      refute alpha_question =~ "update_relationship :a"
      assert beta_question =~ "add_attribute :note, :string"
      refute beta_question =~ "update_relationship :a"
    end

    test "writes the changes making a to-one optional above the blocks asking for a fill" do
      fill = fn entity, name ->
        %{
          kind: :fill,
          entity_type: entity,
          attributes: [name],
          members: [{:update_attribute, name, [optional: false]}],
          withheld_ops: [],
          freeing_ops: []
        }
      end

      update = fn name, changes ->
        %{op: :update_relationship, entity_type: MyApp.Beta, name: name, changes: changes}
      end

      plan = %{
        ops: [
          update.(:a, optional: true, unique: true),
          update.(:c, optional: true, type: MyApp.Gamma),
          update.(:g, type: MyApp.Gamma),
          update.(:d, type: [MyApp.Alpha]),
          update.(:e, unique: true),
          %{op: :delete_relationship, entity_type: MyApp.Beta, name: :f}
        ],
        questions: [fill.(MyApp.Alpha, :title), fill.(MyApp.Beta, :rank)]
      }

      [before_questions, _alpha_question, beta_question] =
        plan
        |> render(@module)
        |> String.split("# RESOLVE:")

      assert before_questions =~
               "update_entity_type MyApp.Beta do\n" <>
                 "    update_relationship :a, optional: true, unique: true\n" <>
                 "  end\n\n" <>
                 "  update_entity_type MyApp.Alpha do"

      # A retarget, optional or not, a to-many and a delete change what Beta's own backfill can still
      # read.
      beta_lines = String.split(beta_question, "\n")

      for line <- [
            "update_relationship :c, optional: true, type: MyApp.Gamma",
            "update_relationship :d, type: [MyApp.Alpha]",
            "update_relationship :g, type: MyApp.Gamma",
            "update_relationship :e, unique: true",
            "delete_relationship :f"
          ] do
        assert ("    " <> line) in beta_lines
      end
    end

    # An answer can take away a member whose column a fill takes, so the fills come below it.
    test "writes the fills last, with the ops freeing a column one takes above them" do
      to_many = %{
        op: :update_relationship,
        entity_type: MyApp.Beta,
        name: :place,
        changes: [type: [MyApp.Alpha]]
      }

      fill = %{kind: :fill, withheld_ops: [], freeing_ops: []}

      plan = %{
        ops: [%{op: :delete_attribute, entity_type: MyApp.Beta, name: :note}, to_many],
        questions: [
          Map.merge(fill, %{
            entity_type: MyApp.Alpha,
            attributes: [:title],
            members: [{:update_attribute, :title, [optional: false]}]
          }),
          Map.merge(fill, %{
            entity_type: MyApp.Beta,
            attributes: [:place_id],
            members: [{:add_attribute, :place_id, :uuid, []}],
            freeing_ops: [to_many]
          }),
          %{
            kind: :relationships,
            entity_type: MyApp.Beta,
            deleted: [:foo],
            added: [:bar],
            hints: [],
            withheld_ops: [%{op: :delete_unique, entity_type: MyApp.Beta, fields: [:foo, :place]}]
          },
          Map.merge(fill, %{
            entity_type: MyApp.Beta,
            attributes: [:rank],
            members: [{:update_attribute, :rank, [optional: false]}],
            freeing_ops: [to_many]
          })
        ]
      }

      [_alpha_block, beta_block] =
        plan
        |> render(@module)
        |> String.split("update_entity_type MyApp.Beta do\n")

      [_header, rename_question, place_question, rank_question] =
        String.split(beta_block, "# RESOLVE:")

      # The to-many change still takes :place from under the key the answer can respell.
      assert rename_question =~ "the ops below take :place from it"

      assert [_question, "\n    update_relationship :place, type: [MyApp.Alpha]\n    "] =
               String.split(rename_question, ~r/resolve! :relationships, .*/)

      notes =
        "    # The lines above free a column a fill in this block takes. To fill from what one " <>
          "of them\n    # takes away, rename that member there instead, fill from the new name, " <>
          "then write the line\n    # below for the new name, renaming the member back after " <>
          "it if it stays:\n" <>
          "    #   update_relationship :place, type: [MyApp.Alpha]\n" <>
          "    # The answers above come first, since one can free a column a fill takes - one " <>
          "taking away\n    # what a backfill reads renames the member there and takes it " <>
          "away below, or goes below the\n    # fills when it frees no column a fill takes.\n"

      assert place_question =~ notes
      assert rank_question =~ notes

      assert rank_question =~
               "resolve! :fill, attributes: [:rank]\n    delete_attribute :note\n  end\nend"
    end

    # A roles answer frees no column.
    for {label, other_questions} <- [
          {"nothing else", []},
          {"only roles",
           [
             %{
               kind: :roles,
               entity_type: MyApp.Task,
               deleted: [MyApp.Roles.Legacy],
               added: [MyApp.Roles.Maintainer],
               hints: [],
               withheld_ops: []
             }
           ]}
        ] do
      test "notes no answers above a fill whose block asks #{label} besides" do
        fill = %{
          kind: :fill,
          entity_type: MyApp.Task,
          attributes: [:rank],
          members: [{:update_attribute, :rank, [optional: false]}],
          withheld_ops: [],
          freeing_ops: []
        }

        plan = %{ops: [], questions: [fill | unquote(Macro.escape(other_questions))]}

        refute render(plan, @module) =~ "The answers above"
      end
    end

    test "writes a tightening beside a type change as two ops when it backfills" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Task,
            attributes: [:rank],
            members: [{:update_attribute, :rank, [optional: false, type: :string]}],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      rendered = render(plan, @module)

      assert rendered =~
               "#   update_attribute :rank, type: :string  - first, as an op of its own"

      assert rendered =~ "#   update_attribute :rank, optional: false, backfill: <value or"

      assert rendered =~
               "#   update_attribute :rank, optional: false, type: :string  - every row already"
    end

    test "keeps the other changes in the answer leaving the member optional" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Task,
            attributes: [:rank],
            members: [{:update_attribute, :rank, [max: 10, optional: false]}],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      assert render(plan, @module) =~
               "#   update_attribute :rank, max: 10  - keep optional: true on :rank in the entity " <>
                 "type, the\n    #                                      nils stay"
    end

    test "writes a block creating an entity type above the others" do
      plan = %{
        ops: [
          %{
            op: :add_relationship,
            entity_type: MyApp.Alpha,
            name: :zed,
            type: MyApp.Zed,
            opts: [optional: true]
          },
          %{op: :create_entity_type, entity_type: MyApp.Zed}
        ],
        questions: []
      }

      rendered = render(plan, @module)

      {create_at, _length} = :binary.match(rendered, "create_entity_type MyApp.Zed")
      {update_at, _length} = :binary.match(rendered, "update_entity_type MyApp.Alpha")

      assert create_at < update_at
    end

    test "renders a fill question with its answers" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Task,
            attributes: [:title],
            members: [{:add_attribute, :title, :string, []}],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Task do
        # RESOLVE: :title is required, and MyApp.Task already holds rows - they need a value.
        # Write the op with one of these, then delete the resolve! line. API:
        #   add_attribute :title, :string, backfill: <value or expression>  - existing rows receive
        #                                                    it, once, computed from each row when it
        #                                                    names the row's fields
        #   add_attribute :title, :string, backfill: fn field -> <query words> end  - the same, in one
        #                                                    update
        #   add_attribute :title, :string, backfill: fn field -> <Elixir> end  - the same, run row by
        #                                                    row
        #   add_attribute :title, :string, default: <value>  - existing rows receive it, and so does
        #                                                    every row created without one from now on
        #   add_attribute :title, :string, optional: true  - existing rows stay empty
        resolve! :fill, attributes: [:title]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "leaves the default answer out of a fill question for a unique attribute" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Task,
            attributes: [:slug],
            members: [{:add_attribute, :slug, :string, [unique: true]}],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Task do
        # RESOLVE: :slug is required, and MyApp.Task already holds rows - they need a value.
        # Write the op with one of these, then delete the resolve! line. API:
        #   add_attribute :slug, :string, unique: true, backfill: <value or expression>  - existing
        #                                                                 rows receive it, once,
        #                                                                 computed from each row when
        #                                                                 it names the row's fields
        #   add_attribute :slug, :string, unique: true, backfill: fn field -> <query words> end  - the
        #                                                                 same, in one update
        #   add_attribute :slug, :string, unique: true, backfill: fn field -> <Elixir> end  - the
        #                                                                 same, run row by row
        #   add_attribute :slug, :string, unique: true, optional: true  - existing rows stay empty
        resolve! :fill, attributes: [:slug]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a move question above the op and the deletes its answers leave" do
      link = %{
        op: :add_relationship,
        entity_type: MyApp.Trip,
        name: :address,
        type: MyApp.Address,
        opts: [optional: true]
      }

      plan = %{
        ops: [%{op: :delete_attribute, entity_type: MyApp.Trip, name: :street}, link],
        questions: [
          %{
            kind: :move,
            entity_type: MyApp.Trip,
            target: MyApp.Address,
            attributes: [:street],
            moves: [
              %{
                op: link,
                value: {:create, [street: :street]},
                target: MyApp.Address,
                attributes: [:street],
                later_ops: [],
                notes: []
              }
            ],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Trip do
        # RESOLVE: :street disappeared from MyApp.Trip as :address to MyApp.Address appeared, which
        # declares the same.
        # To move their values, write this in place of the :address line below, then delete the
        # resolve! line. To drop them, delete the resolve! line alone. API:
        #   add_relationship :address, MyApp.Address, optional: true, backfill: create(street:
        #       street)  - each row holding a value gets a MyApp.Address of its own, with what it
        #       reads deleted below
        resolve! :move, attributes: [:street], to: MyApp.Address
        add_relationship :address, MyApp.Address, optional: true
        delete_attribute :street
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a move question offering several to-ones" do
      moves =
        for name <- [:home, :work] do
          %{
            op: %{
              op: :add_relationship,
              entity_type: MyApp.Trip,
              name: name,
              type: MyApp.Address,
              opts: [optional: true]
            },
            value: {:create, [street: :street, trip: :id]},
            target: MyApp.Address,
            attributes: [:street],
            later_ops: [],
            notes: []
          }
        end

      plan = %{
        ops: Enum.map(moves, & &1.op),
        questions: [
          %{
            kind: :move,
            entity_type: MyApp.Trip,
            target: MyApp.Address,
            attributes: [:street],
            moves: moves,
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      rendered = render(plan, @module)

      assert rendered =~
               "as :home, :work to MyApp.Address appeared,\n    # which declares the same.\n"

      assert rendered =~ "To move their values, write one of these in place of its line below, "

      assert rendered =~
               "#   add_relationship :work, MyApp.Address, optional: true, " <>
                 "backfill: create(street: street,\n    #       trip_id: id)  - each row gets a " <>
                 "MyApp.Address"
    end

    test "renders a move question whose link points from the target" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :move,
            entity_type: MyApp.Trip,
            target: MyApp.Address,
            attributes: [:street],
            moves: [
              %{
                op: %{
                  op: :add_relationship,
                  entity_type: MyApp.Trip,
                  name: :tmp_address,
                  type: MyApp.Address,
                  opts: [optional: true]
                },
                value: {:create, [street: :street, trip: :id]},
                target: MyApp.Address,
                attributes: [:street],
                later_ops: [
                  %{op: :delete_relationship, entity_type: MyApp.Trip, name: :tmp_address}
                ],
                notes: []
              }
            ],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Trip do
        # RESOLVE: :street disappeared from MyApp.Trip as :trip to it appeared on MyApp.Address, which
        # declares the same.
        # To move their values, write both ops here, then delete the resolve! line. To drop them,
        # delete the resolve! line alone. API:
        #   add_relationship :tmp_address, MyApp.Address, optional: true, backfill: create(street:
        #       street, trip_id: id)  - each row gets a MyApp.Address of its own, with what it reads
        #       deleted below
        #   delete_relationship :tmp_address
        resolve! :move, attributes: [:street], to: MyApp.Address
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "says what a suggested backfill needs besides" do
      move = fn name, value, notes ->
        %{
          op: %{op: :add_relationship, name: name, type: MyApp.Address, opts: [optional: true]},
          value: value,
          target: MyApp.Address,
          attributes: [:street],
          later_ops: [],
          notes: notes
        }
      end

      plan = %{
        ops: [],
        questions: [
          %{
            kind: :relationships,
            entity_type: MyApp.Trip,
            deleted: [:place],
            added: [:home, :work],
            hints: [],
            moves: [
              move.(:home, {:create, [street: :street]},
                gives: [:zip],
                nils_refused: [:street, :city]
              ),
              move.(:work, {:path, [:place, :street]}, [:nil_refused, name_taken: :place])
            ],
            withheld_ops: []
          }
        ]
      }

      rendered = render(plan, @module)

      assert rendered =~
               "with what it reads\n    # deleted below, giving :zip too, but a row whose :street or " <>
                 ":city is nil is refused, so give\n    # it a value, like street: " <>
                 "coalesce(street, <value>)\n"

      assert rendered =~
               "read through :place, which is deleted below,\n    # but a row it's nil in is " <>
                 "refused, so give those a value, like coalesce(place.street,\n    # <value>), " <>
                 "above the add_attribute of :place when that's another line\n"
    end

    test "quotes the names in a suggested backfill that need it" do
      move = fn name, value ->
        %{
          op: %{op: :add_relationship, name: name, type: MyApp.Address, opts: [optional: true]},
          value: value,
          target: MyApp.Address,
          attributes: [:street],
          later_ops: [],
          notes: []
        }
      end

      plan = %{
        ops: [],
        questions: [
          %{
            kind: :relationships,
            entity_type: MyApp.Trip,
            deleted: [:place],
            added: [:home, :work],
            hints: [],
            moves: [
              move.(:home, {:create, [street: :street, "trip-link": :id]}),
              move.(:work, {:path, [:place, :"street-name"]})
            ],
            withheld_ops: []
          }
        ]
      }

      rendered = render(plan, @module)

      assert rendered =~ ~s|# create(street: street, "trip-link_id": id)  -|
      assert rendered =~ ~s|# place."street-name"  -|
    end

    test "says what to move when two blocks need each other both ways" do
      question = fn entity_type, target ->
        op = %{
          op: :add_relationship,
          entity_type: entity_type,
          name: :link,
          type: target,
          opts: [optional: true]
        }

        %{
          kind: :move,
          entity_type: entity_type,
          target: target,
          attributes: [:code],
          moves: [
            %{
              op: op,
              value: {:create, [code: :code]},
              target: target,
              attributes: [:code],
              later_ops: [],
              notes: []
            }
          ],
          withheld_ops: [],
          freeing_ops: []
        }
      end

      plan = %{
        ops: [],
        questions: [
          question.(MyApp.Address, MyApp.Trip),
          question.(MyApp.Trip, MyApp.Address)
        ]
      }

      rendered = render(plan, @module)

      assert rendered =~ "# Write what the create needs of MyApp.Trip above it.\n"
      refute rendered =~ "# Write what the create needs of MyApp.Address above it."
    end

    test "names what several creates need of a type below them, each part once" do
      move = fn entity_type, name, target, missing_parts ->
        %{
          op: %{
            op: :add_relationship,
            entity_type: entity_type,
            name: name,
            type: target,
            opts: [optional: true]
          },
          value: {:create, [city: :city]},
          target: target,
          attributes: [:city],
          later_ops: [],
          notes: [],
          missing_parts: missing_parts
        }
      end

      question = fn entity_type, target, moves ->
        %{
          kind: :move,
          entity_type: entity_type,
          target: target,
          attributes: [:city],
          moves: moves,
          withheld_ops: [],
          freeing_ops: []
        }
      end

      type_change = "the type change of :city, below the backfill reading it"
      values = "the new values of :kind"

      plan = %{
        ops: [],
        questions: [
          question.(MyApp.Address, MyApp.Trip, [
            move.(MyApp.Address, :home, MyApp.Trip, [values, type_change]),
            move.(MyApp.Address, :work, MyApp.Trip, [type_change, "the add_attribute of :code"])
          ]),
          question.(MyApp.Trip, MyApp.Address, [
            move.(MyApp.Trip, :address, MyApp.Address, [])
          ])
        ]
      }

      assert plan
             |> render(@module)
             |> String.replace(~r/\s+(# *)?/, " ") =~
               "Write what the create needs of MyApp.Trip above it: #{values}, #{type_change}, and " <>
                 "the add_attribute of :code."
    end

    test "puts blocks that need each other above another one reads" do
      replayed =
        model(%{
          MyApp.Address => %{attributes: [{:street, :string, []}]},
          MyApp.Trip => %{
            attributes: [{:m, :string, []}],
            relationships: [{:address, MyApp.Address, [optional: true]}]
          },
          MyApp.Zone => %{attributes: [{:n, :string, []}]}
        })

      current =
        model(%{
          MyApp.Address => %{attributes: [{:street, :integer, []}]},
          MyApp.Trip => %{
            attributes: [{:n, :string, [optional: true]}, {:street, :string, [optional: true]}],
            relationships: [{:zone, MyApp.Zone, [optional: true]}]
          },
          MyApp.Zone => %{
            attributes: [{:m, :string, [optional: true]}],
            relationships: [{:trip, MyApp.Trip, [optional: true]}]
          }
        })

      rendered =
        replayed
        |> Diff.diff(current)
        |> render(@module)

      assert [_before, trip, address, zone] = String.split(rendered, ~r/(?=update_entity_type )/)
      assert trip =~ "update_entity_type MyApp.Trip do"
      assert address =~ "update_entity_type MyApp.Address do"
      assert zone =~ "update_entity_type MyApp.Zone do"

      assert trip =~ "# Write what the create needs of MyApp.Zone above it.\n"
      refute rendered =~ "Write what takes away what it reads"
      refute zone =~ "Write what the create needs"
    end

    # Each type is given as its attributes and to-ones before the file and after it. An attribute moves
    # to the type gaining it, through a to-one the source gains, a to-one it loses, or a temporary one.
    for {label, types, order} <- [
          # Address, Carrier and Depot each make rows of the next through a temporary to-one, so none of
          # them can go first with its create standing. Trip and Zone need only each other.
          {"keeps the first block of a cycle when only one of another cycle could go above it",
           %{
             MyApp.Address => {[:a], [], [:c], [depot: MyApp.Depot]},
             MyApp.Carrier => {[:b], [], [:a], [address: MyApp.Address]},
             MyApp.Depot => {[:c], [], [:b], [carrier: MyApp.Carrier]},
             MyApp.Trip => {[:d], [], [:e], [zone: MyApp.Zone]},
             MyApp.Zone => {[:e], [], [:d], [trip: MyApp.Trip]}
           }, ~w(Address Depot Carrier Trip Zone)},
          # The same cycle, with Bus in it, which can go first but gets none of the creates standing.
          {"keeps the first block of a cycle when the one that could go above it doesn't help its create",
           %{
             MyApp.Address => {[:a, :x], [], [:c, :y], [bus: MyApp.Bus, depot: MyApp.Depot]},
             MyApp.Bus => {[:y], [], [:x], [address: MyApp.Address]},
             MyApp.Carrier => {[:b], [], [:a], [address: MyApp.Address]},
             MyApp.Depot => {[:c], [], [:b], [carrier: MyApp.Carrier]}
           }, ~w(Address Bus Depot Carrier)},
          # Address reads Zone, so Zone stays below its create wherever Trip goes.
          {"keeps the first block of a cycle when it reads the target of its temporary to-one's create",
           %{
             MyApp.Address => {[:p, :q], [zone: MyApp.Zone], [:n, :r], [trip: MyApp.Trip]},
             MyApp.Trip => {[:r], [], [:q], [address: MyApp.Address]},
             MyApp.Zone => {[:n], [], [:p], [owner: MyApp.Address]}
           }, ~w(Address Trip Zone)},
          # Depot, the target, makes rows of Carrier through a temporary to-one, and reads it too.
          {"keeps the first block of a cycle when the target's own create would be refused above it",
           %{
             MyApp.Address => {[:p], [], [:q], []},
             MyApp.Carrier => {[:n, :s], [], [:r], [owner: MyApp.Depot]},
             MyApp.Depot =>
               {[:q, :r], [carrier: MyApp.Carrier], [:n, :p, :s], [address: MyApp.Address]}
           }, ~w(Address Carrier Depot)},
          # Trip, the target, gives Zone's :v its new type, which waits below Yard's path reading it.
          {"puts what the target's own create needs above it first in a cycle",
           %{
             MyApp.Address => {[:a], [], [:k], []},
             MyApp.Order => {[], [], [], []},
             MyApp.Trip => {[:v], [], [:a], [owner: MyApp.Address]},
             MyApp.Yard => {[:k], [zone: MyApp.Zone], [v: :integer], [address: MyApp.Address]},
             MyApp.Zone => {[v: :integer], [boss: MyApp.Order], [:v], [boss: MyApp.Trip]}
           }, ~w(Yard Zone Trip Address)},
          # Address makes rows of Carrier through a temporary to-one, and Depot reads Carrier.
          {"puts the target of a temporary to-one's create first in a cycle, below the block reading it",
           %{
             MyApp.Address => {[:p], [], [:z], []},
             MyApp.Carrier => {[:n], [], [:p], [owner: MyApp.Address]},
             MyApp.Depot => {[:z], [carrier: MyApp.Carrier], [:n], [address: MyApp.Address]}
           }, ~w(Depot Carrier Address)}
        ] do
      test label do
        optional = [optional: true]
        types = unquote(Macro.escape(types))

        attribute = fn
          {name, type}, opts -> {name, type, opts}
          name, opts -> {name, :string, opts}
        end

        replayed =
          types
          |> Map.new(fn {type, {attributes, links, _new_attributes, _new_links}} ->
            {type,
             %{
               attributes: Enum.map(attributes, &attribute.(&1, [])),
               relationships: Enum.map(links, fn {name, target} -> {name, target, optional} end)
             }}
          end)
          |> model()

        current =
          types
          |> Map.new(fn {type, {_old_attributes, _old_links, attributes, links}} ->
            {type,
             %{
               attributes: Enum.map(attributes, &attribute.(&1, optional)),
               relationships: Enum.map(links, fn {name, target} -> {name, target, optional} end)
             }}
          end)
          |> model()

        rendered =
          replayed
          |> Diff.diff(current)
          |> render(@module)

        written =
          ~r/^  update_entity_type MyApp\.(\w+) do$/m
          |> Regex.scan(rendered, capture: :all_but_first)
          |> Enum.concat()

        assert written == unquote(order)
        assert rendered =~ "add_relationship :tmp_"
      end
    end

    test "puts blocks that need each other below another such pair one needs" do
      question = fn entity_type, target ->
        %{
          kind: :move,
          entity_type: entity_type,
          target: target,
          attributes: [:code],
          moves: [
            %{
              op: %{
                op: :add_relationship,
                entity_type: entity_type,
                name: :link,
                type: target,
                opts: [optional: true]
              },
              value: {:create, [code: :code]},
              target: target,
              attributes: [:code],
              later_ops: [],
              notes: []
            }
          ],
          withheld_ops: [],
          freeing_ops: []
        }
      end

      plan = %{
        ops: [],
        questions: [
          question.(MyApp.A, MyApp.B),
          question.(MyApp.B, MyApp.A),
          question.(MyApp.B, MyApp.C),
          question.(MyApp.C, MyApp.D),
          question.(MyApp.D, MyApp.C)
        ]
      }

      blocks = Regex.scan(~r/update_entity_type (\S+) do/, render(plan, @module))

      assert Enum.map(blocks, &List.last/1) == ["MyApp.C", "MyApp.D", "MyApp.A", "MyApp.B"]
    end

    test "writes what goes above the fills of a type that's only read in one block" do
      path = %{
        op: %{op: :add_attribute, entity_type: MyApp.Trip, name: :street, type: :string, opts: []},
        value: {:path, [:address, :street]},
        target: MyApp.Address,
        attributes: [:street],
        later_ops: [],
        notes: []
      }

      op = fn kind, name, fields ->
        Map.merge(%{op: kind, entity_type: MyApp.Address, name: name}, fields)
      end

      plan = %{
        ops: [
          %{op: :create_entity_type, entity_type: MyApp.Zone},
          %{op: :delete_unique, entity_type: MyApp.Address, fields: [:code, :zone]},
          op.(:delete_relationship, :depot, %{}),
          op.(:delete_attribute, :street, %{}),
          op.(:update_relationship, :boss, %{changes: [optional: true]}),
          op.(:update_relationship, :zone, %{changes: [type: [MyApp.Zone]]}),
          %{op: :delete_attribute, entity_type: MyApp.Aaa, name: :note}
        ],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Trip,
            attributes: [:street],
            members: [{:add_attribute, :street, :string, []}],
            moves: [path],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      rendered = render(plan, @module)

      assert rendered =~
               "  create_entity_type MyApp.Zone do\n  end\n\n" <>
                 "  update_entity_type MyApp.Address do\n" <>
                 "    delete_unique [:code, :zone]\n" <>
                 "    update_relationship :boss, optional: true\n" <>
                 "    delete_relationship :depot\n" <>
                 "    update_relationship :zone, type: [MyApp.Zone]\n" <>
                 "  end\n\n" <>
                 "  update_entity_type MyApp.Aaa do\n"

      assert String.ends_with?(
               rendered,
               "  update_entity_type MyApp.Address do\n    delete_attribute :street\n  end\nend\n"
             )
    end

    # The key waits for the answer, so the delete of what it names does too.
    test "keeps a delete a withheld key names in the block of a type that's only read" do
      path = %{
        op: %{op: :add_attribute, entity_type: MyApp.Trip, name: :street, type: :string, opts: []},
        value: {:path, [:address, :street]},
        target: MyApp.Address,
        attributes: [:street],
        later_ops: [],
        notes: []
      }

      plan = %{
        ops: [%{op: :delete_relationship, entity_type: MyApp.Address, name: :boss}],
        questions: [
          %{
            kind: :relationships,
            entity_type: MyApp.Address,
            deleted: [:order],
            added: [:depot],
            hints: [],
            withheld_ops: [
              %{op: :delete_unique, entity_type: MyApp.Address, fields: [:boss, :order]},
              %{op: :delete_relationship, entity_type: MyApp.Address, name: :order}
            ]
          },
          %{
            kind: :fill,
            entity_type: MyApp.Trip,
            attributes: [:street],
            members: [{:add_attribute, :street, :string, []}],
            moves: [path],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      rendered = render(plan, @module)

      assert [_before, trip, address] =
               String.split(rendered, ~r/(?=update_entity_type MyApp)/)

      assert trip =~ "update_entity_type MyApp.Trip do"
      assert address =~ "update_entity_type MyApp.Address do"
      assert address =~ "\n    delete_relationship :boss\n"
    end

    test "says where a delete of an entity type a suggested backfill reads goes" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :entity_types,
            deleted: [MyApp.Address],
            added: [MyApp.Invoice],
            hints: [],
            withheld_ops: []
          },
          %{
            kind: :fill,
            entity_type: MyApp.Trip,
            attributes: [:street],
            members: [{:add_attribute, :street, :string, []}],
            moves: [
              %{
                op: %{op: :add_attribute, name: :street},
                value: {:path, [:address, :street]},
                target: MyApp.Address,
                attributes: [:street],
                later_ops: [],
                notes: []
              }
            ],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      assert render(plan, @module) =~
               "# A backfill suggested below reads MyApp.Address - write a delete_entity_type of it " <>
                 "below that\n  # backfill.\n  resolve! :entity_types"
    end

    test "says how a backfill reads through a to-one an answer above can rename" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :relationships,
            entity_type: MyApp.Trip,
            deleted: [:address],
            added: [:place],
            hints: [],
            withheld_ops: []
          },
          %{
            kind: :fill,
            entity_type: MyApp.Trip,
            attributes: [:street],
            members: [{:add_attribute, :street, :string, []}],
            moves: [
              %{
                op: %{op: :add_attribute, name: :street},
                value: {:path, [:address, :street]},
                target: MyApp.Address,
                attributes: [:street],
                later_ops: [],
                notes: []
              }
            ],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      assert render(plan, @module) =~
               "# A backfill reading through a to-one an answer above renames takes its new name."
    end

    test "opens a fill question with the create moving values into a required to-one" do
      op = %{op: :add_relationship, name: :address, type: MyApp.Address, opts: []}

      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Trip,
            attributes: [:address],
            members: [{:add_relationship, :address, MyApp.Address, []}],
            moves: [
              %{
                op: op,
                value: {:create, [street: :street]},
                target: MyApp.Address,
                attributes: [:street],
                later_ops: [],
                notes: []
              }
            ],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Trip do
        # RESOLVE: :address is required, and MyApp.Trip already holds rows - they need a value.
        # MyApp.Address, which :address points at, declares the :street disappearing here - the create
        # line moves their values, any other leaves them, and a deleted attribute takes its values
        # with it.
        # Write the op with one of these, then delete the resolve! line. API:
        #   add_relationship :address, MyApp.Address, backfill: create(street: street)  - each row
        #                                                               gets a MyApp.Address of its
        #                                                               own, with what it reads
        #                                                               deleted below
        #   add_relationship :address, MyApp.Address, backfill: <entity or id>  - existing rows
        #                                                               receive it, once, computed
        #                                                               from each row when it names
        #                                                               the row's fields
        #   add_relationship :address, MyApp.Address, backfill: fn field -> <query words> end  - the
        #                                                               same, in one update
        #   add_relationship :address, MyApp.Address, backfill: fn field -> <Elixir> end  - the same,
        #                                                               run row by row
        #   add_relationship :address, MyApp.Address, optional: true  - existing rows stay empty
        resolve! :fill, attributes: [:address]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "opens a tightening question with the create moving values into the rows holding nil" do
      op = %{op: :update_relationship, name: :address, changes: [optional: false]}

      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Trip,
            attributes: [:address],
            members: [{:update_relationship, :address, [optional: false]}],
            moves: [
              %{
                op: op,
                value: {:create, [street: :street]},
                target: MyApp.Address,
                attributes: [:street],
                later_ops: [],
                notes: []
              }
            ],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      assert render(plan, @module) =~
               "API:\n    #   update_relationship :address, optional: false, backfill: " <>
                 "create(street: street)  - each\n" <>
                 "    #                                                    row holding nil gets a " <>
                 "MyApp.Address of\n    #                                                    its own"
    end

    test "renders a fill question for merged attributes that need no value" do
      move = fn name ->
        %{
          op: %{op: :add_attribute, name: name},
          value: {:path, [:address, name]},
          target: MyApp.Address,
          attributes: [name],
          later_ops: [],
          notes: []
        }
      end

      plan = %{
        ops: [],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Trip,
            attributes: [:city, :zip],
            members: [
              {:add_attribute, :city, :string, [optional: true]},
              {:add_attribute, :zip, :string, [default: "", min_length: 0]}
            ],
            moves: [move.(:city), move.(:zip)],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Trip do
        # RESOLVE: :city, :zip appeared on MyApp.Trip as :address disappeared.
        # MyApp.Address, which the disappearing :address points at, declares :city, :zip too - a line
        # reading through :address moves the values, any other leaves them out.
        # Write one op for each member, with one of its lines here, then delete the resolve! line.
        # API:
        #   add_attribute :city, :string, optional: true, backfill: address.city  - existing rows
        #                                                   receive it, once, read through :address,
        #                                                   which is deleted below
        #   add_attribute :city, :string, optional: true  - existing rows stay empty
        #   add_attribute :zip, :string, default: "", min_length: 0, backfill: address.zip  - existing
        #                                                   rows receive it, once, read through
        #                                                   :address, which is deleted below
        #   add_attribute :zip, :string, default: "", min_length: 0  - existing rows receive the
        #                                                   default
        resolve! :fill, attributes: [:city, :zip]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a move in a question about what could be a rename" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :attributes,
            entity_type: MyApp.Trip,
            deleted: [:code],
            added: [:street],
            hints: [],
            moves: [
              %{
                op: %{op: :add_attribute, name: :street, type: :string, opts: []},
                value: {:path, [:address, :street]},
                target: MyApp.Address,
                attributes: [:street],
                later_ops: [],
                notes: []
              }
            ],
            withheld_ops: []
          }
        ]
      }

      assert render(plan, @module) =~
               "# Moving the values: add_attribute :street, :string, backfill: address.street  " <>
                 "- existing rows\n    # receive it, once, read through :address, which is deleted " <>
                 "below\n    # A line moving values goes above the ones taking away what " <>
                 "it reads, which it calls by the\n    # name it has there, and below the ones " <>
                 "freeing the name or column it takes.\n    resolve! :attributes"
    end

    test "says how to move a value whose column the line takes" do
      rendered_fun = fn op, value ->
        move = %{
          op: Map.put(op, :opts, optional: true),
          value: value,
          target: MyApp.Address,
          attributes: [:street],
          later_ops: [],
          notes: []
        }

        question = %{
          kind: :attributes,
          entity_type: MyApp.Trip,
          deleted: [:code],
          added: [:street],
          hints: [],
          moves: [move],
          withheld_ops: []
        }

        render(%{ops: [], questions: [question]}, @module)
      end

      to_one = %{op: :add_relationship, name: :address, type: MyApp.Address}
      attribute = %{op: :add_attribute, name: :address_id, type: :string}

      note =
        "or column it takes.\n    # To read what has the column the line takes, rename that member " <>
          "above it, read it by the new\n    # name and delete it below.\n    resolve! :attributes"

      assert rendered_fun.(to_one, {:create, [address_id: :address_id]}) =~ note
      assert rendered_fun.(attribute, {:path, [:address, :address_id]}) =~ note

      refute rendered_fun.(to_one, {:create, [street: :street]}) =~ "rename that member above it"

      refute rendered_fun.(attribute, {:path, [:place, :address_id]}) =~
               "rename that member above it"
    end

    test "renders every entity-scoped op kind" do
      plan = %{
        ops: [
          %{
            op: :update_attribute,
            entity_type: MyApp.Task,
            name: :estimate,
            changes: [default: nil, type: :float]
          },
          %{op: :delete_attribute, entity_type: MyApp.Task, name: :legacy},
          %{
            op: :add_relationship,
            entity_type: MyApp.Task,
            name: :tags,
            type: [MyApp.Tag],
            opts: [optional: true]
          },
          %{
            op: :update_relationship,
            entity_type: MyApp.Task,
            name: :author,
            changes: [type: MyApp.Account]
          },
          %{op: :rename_relationship, entity_type: MyApp.Task, from: :author, to: :creator},
          %{op: :delete_relationship, entity_type: MyApp.Task, name: :project},
          %{op: :add_role, entity_type: MyApp.Task, name: :owner, opts: [extends: :editor]},
          %{
            op: :update_role,
            entity_type: MyApp.Task,
            name: :editor,
            changes: [granted_to: :creator]
          },
          %{op: :rename_role, entity_type: MyApp.Task, from: :moderator, to: :maintainer},
          %{op: :delete_role, entity_type: MyApp.Task, name: :viewer},
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:workspace, :slug], opts: []},
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug]},
          %{
            op: :add_enum_value,
            entity_type: MyApp.Task,
            attribute: :status,
            value: :doing,
            opts: [after: :todo]
          },
          %{
            op: :rename_enum_value,
            entity_type: MyApp.Task,
            attribute: :status,
            from: :done,
            to: :completed
          },
          %{op: :delete_enum_value, entity_type: MyApp.Task, attribute: :status, value: :draft},
          %{
            op: :reorder_enum_values,
            entity_type: MyApp.Task,
            attribute: :status,
            values: [:todo, :doing, :completed]
          }
        ],
        questions: []
      }

      expected = """
      update_entity_type MyApp.Task do
        delete_unique [:kind, :slug]
        update_attribute :estimate, default: nil, type: :float
        delete_attribute :legacy
        add_relationship :tags, [MyApp.Tag], optional: true
        update_relationship :author, type: MyApp.Account
        rename_relationship :author, :creator
        delete_relationship :project
        add_role :owner, extends: :editor
        update_role :editor, granted_to: :creator
        rename_role :moderator, :maintainer
        delete_role :viewer
        add_unique [:workspace, :slug]
        add_enum_value :status, :doing, after: :todo
        rename_enum_value :status, :done, :completed
        delete_enum_value :status, :draft
        # The declared order of :status changed - queries ordering by it sort rows differently now.
        # No value changes: every row keeps what it holds, and the column is rebuilt to apply the
        # order.
        reorder_enum_values :status, [:todo, :doing, :completed]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a key's condition as the entity type writes it" do
      plan = %{
        ops: [
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:workspace, :number],
            opts: [when: [number: {:!=, nil}]]
          },
          %{
            op: :add_unique,
            entity_type: MyApp.Task,
            fields: [:workspace, :team, :number],
            opts: [when: [team: {:!=, nil}, number: {:!=, nil}]]
          }
        ],
        questions: []
      }

      expected = """
      update_entity_type MyApp.Task do
        add_unique [:workspace, :number], when: number != nil
        add_unique [:workspace, :team, :number], when: team != nil and number != nil
      end
      """

      assert render(plan, @module) == module_text(@module, expected)

      ops = compile_rendered(plan)

      assert Enum.map(ops, &Map.delete(&1, :line)) == plan.ops
    end

    test "renders a file that replays to the model holding a key's condition" do
      current =
        model(%{
          MyApp.Task => %{
            attributes: [
              {:number, :integer, [optional: true]},
              {:team, :string, [optional: true]}
            ],
            relationships: [{:workspace, MyApp.User, []}],
            uniques: [
              {[:workspace, :team, :number], [when: [team: {:!=, nil}, number: {:!=, nil}]]}
            ]
          }
        })

      plan = Diff.diff(Model.empty(), current)

      assert plan.questions == []
      assert Model.fold(Model.empty(), compile_rendered(plan)) == current
    end

    test "renders a file that replays to the model an entity type declaring a key's condition " <>
           "gives" do
      current = Model.from_modules([Module1, Module68])
      plan = Diff.diff(Model.empty(), current)

      assert current.entity_types[Module68].uniques == [
               {[:workspace, :number], [when: [number: {:!=, nil}]]}
             ]

      assert plan.questions == []
      assert Model.fold(Model.empty(), compile_rendered(plan)) == current
    end

    # A reorder reads as a refactor and is not one - the declared order is what ordering by the
    # attribute follows - so the draft says what changed, and what did not.
    test "warns above a reorder, saying no value changes" do
      plan = %{
        ops: [
          %{
            op: :reorder_enum_values,
            entity_type: MyApp.Task,
            attribute: :priority,
            values: [:high, :low, :medium]
          }
        ],
        questions: []
      }

      expected = """
      update_entity_type MyApp.Task do
        # The declared order of :priority changed - queries ordering by it sort rows differently now.
        # No value changes: every row keeps what it holds, and the column is rebuilt to apply the
        # order.
        reorder_enum_values :priority, [:high, :low, :medium]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    # inspect cuts a list past 200 items, its default limit, ending it in ... instead of the rest.
    test "writes every value of a long reorder" do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      values = Enum.map(1..250, &:"value_#{&1}")

      plan = %{
        ops: [
          %{op: :reorder_enum_values, entity_type: MyApp.Task, attribute: :status, values: values}
        ],
        questions: []
      }

      assert render(plan, @module) =~
               "reorder_enum_values :status, [\n" <>
                 Enum.map_join(values, ",\n", &"      #{inspect(&1)}") <> "\n    ]"
    end

    test "renders global role ops as flat statements" do
      plan = %{
        ops: [
          %{op: :create_role, role: MyApp.Roles.Support, opts: [extends: [MyApp.Roles.Admin]]},
          %{op: :update_role, role: MyApp.Roles.Owner, changes: [extends: nil]},
          %{op: :rename_role, from: MyApp.Roles.Admin, to: MyApp.Roles.Manager},
          %{op: :delete_role, role: MyApp.Roles.Legacy}
        ],
        questions: []
      }

      expected = """
      create_role MyApp.Roles.Support, extends: [MyApp.Roles.Admin]

      update_role MyApp.Roles.Owner, extends: nil

      rename_role MyApp.Roles.Admin, MyApp.Roles.Manager

      delete_role MyApp.Roles.Legacy
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders an entity-scoped question inside its block, before the ops" do
      plan = %{
        ops: [
          %{
            op: :add_attribute,
            entity_type: MyApp.Task,
            name: :priority,
            type: :integer,
            opts: [backfill: 0]
          }
        ],
        questions: [
          %{
            kind: :attributes,
            entity_type: MyApp.Task,
            deleted: [:desc, :name],
            added: [:body, :title],
            hints: [{:rename, :name, :title}],
            withheld_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Task do
        # RESOLVE: :desc, :name disappeared from the attributes - :body, :title appeared.
        # Write the ops that express what happened, then delete the resolve! line. API:
        #   rename_attribute :old, :new                - the column is renamed, its data kept
        #   delete_attribute :name                     - the column and its data are dropped
        #   add_attribute :name, :type, opts           - a new column, empty for existing rows
        # Looks likely: rename_attribute :name, :title
        resolve! :attributes, deleted: [:desc, :name], added: [:body, :title]
        add_attribute :priority, :integer, backfill: 0
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "says what each answer does to the keys withheld with the question" do
      plan = %{
        ops: [%{op: :add_unique, entity_type: MyApp.Task, fields: [:slug, :title], opts: []}],
        questions: [
          %{
            kind: :attributes,
            entity_type: MyApp.Task,
            deleted: [:name],
            added: [:title],
            hints: [{:rename, :name, :title}],
            withheld_ops: [
              %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :name]},
              %{
                op: :add_attribute,
                entity_type: MyApp.Task,
                name: :title,
                type: :string,
                opts: []
              },
              %{op: :delete_attribute, entity_type: MyApp.Task, name: :name},
              %{op: :add_unique, entity_type: MyApp.Task, fields: [:kind, :title], opts: []}
            ]
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Task do
        # RESOLVE: :name disappeared from the attributes - :title appeared.
        # Write the ops that express what happened, then delete the resolve! line. API:
        #   rename_attribute :old, :new                - the column is renamed, its data kept
        #   delete_attribute :name                     - the column and its data are dropped
        #   add_attribute :name, :type, opts           - a new column, empty for existing rows
        # Looks likely: rename_attribute :name, :title
        # Key [:kind, :name] names what disappeared - a rename carries it along, a delete needs
        # delete_unique [:kind, :name] first
        # Key [:kind, :title] names what appeared - the next run adds it to draft.ex if the answer
        # leaves it out
        resolve! :attributes, deleted: [:name], added: [:title]
        add_unique [:slug, :title]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "names a withheld key with its condition" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :attributes,
            entity_type: MyApp.Task,
            deleted: [:name],
            added: [:title],
            hints: [{:rename, :name, :title}],
            withheld_ops: [
              %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :name]},
              %{
                op: :add_attribute,
                entity_type: MyApp.Task,
                name: :title,
                type: :string,
                opts: [optional: true]
              },
              %{op: :delete_attribute, entity_type: MyApp.Task, name: :name},
              %{
                op: :add_unique,
                entity_type: MyApp.Task,
                fields: [:kind, :title],
                opts: [when: [title: {:!=, nil}]]
              }
            ]
          }
        ]
      }

      assert render(plan, @module) =~
               "# Key [:kind, :title], when: title != nil names what appeared - the next run adds " <>
                 "it to\n    # draft.ex if the answer leaves it out\n"
    end

    test "warns when the ops below a question take a field from a key withheld with it" do
      plan = %{
        ops: [
          %{op: :delete_relationship, entity_type: MyApp.Task, name: :workspace},
          %{
            op: :update_relationship,
            entity_type: MyApp.Task,
            name: :owner,
            changes: [type: [MyApp.User]]
          },
          %{
            op: :update_relationship,
            entity_type: MyApp.Task,
            name: :team,
            changes: [type: MyApp.Group]
          },
          %{op: :delete_attribute, entity_type: MyApp.Task, name: :legacy}
        ],
        questions: [
          %{
            kind: :attributes,
            entity_type: MyApp.Task,
            deleted: [:slug],
            added: [:handle],
            hints: [],
            withheld_ops: [
              %{
                op: :delete_unique,
                entity_type: MyApp.Task,
                fields: [:workspace, :owner, :team, :slug]
              }
            ]
          }
        ]
      }

      rendered = render(plan, @module)

      assert rendered =~
               "# Key [:workspace, :owner, :team, :slug] names what disappeared - a rename " <>
                 "carries it along, a\n    # delete needs delete_unique [:workspace, :owner, " <>
                 ":team, :slug] first - the ops below take\n    # :workspace, :owner from it, so " <>
                 "a rename leaves the key needing a delete_unique of its own\n"
    end

    # The answer to the fill question brings an attribute under the name the relationship
    # still holds, and the replay refuses that while a key names it.
    test "renders the keys that leave above the questions of their block" do
      plan = %{
        ops: [
          %{op: :delete_unique, entity_type: MyApp.Task, fields: [:owner, :slug]},
          %{op: :delete_relationship, entity_type: MyApp.Task, name: :owner},
          %{op: :add_unique, entity_type: MyApp.Task, fields: [:owner, :slug], opts: []}
        ],
        questions: [
          %{
            kind: :fill,
            entity_type: MyApp.Task,
            attributes: [:owner],
            members: [{:add_attribute, :owner, :string, []}],
            withheld_ops: [],
            freeing_ops: []
          }
        ]
      }

      module = migration_module(random_module())
      rendered = render(plan, module)

      lines =
        rendered
        |> String.split("\n")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == ""))

      block_start = Enum.find_index(lines, &(&1 == "update_entity_type MyApp.Task do"))

      assert [
               "update_entity_type MyApp.Task do",
               "delete_unique [:owner, :slug]",
               "# RESOLVE: :owner is required" <> _rest | _lines
             ] = Enum.drop(lines, block_start)

      assert Enum.take(lines, -5) == [
               "resolve! :fill, attributes: [:owner]",
               "delete_relationship :owner",
               "add_unique [:owner, :slug]",
               "end",
               "end"
             ]

      answered =
        String.replace(
          rendered,
          "resolve! :fill, attributes: [:owner]",
          ~s(add_attribute :owner, :string, backfill: "x")
        )

      replayed =
        model(%{
          MyApp.Task => %{
            attributes: [{:slug, :string, []}],
            relationships: [{:owner, MyApp.User, []}],
            uniques: [{[:owner, :slug], []}]
          }
        })

      Code.compile_string(answered, "app/migrations/20260813091522000.ex")

      ops = module.__hologram_migration__().ops

      assert Model.fold(replayed, ops).entity_types[MyApp.Task] == %{
               attributes: [{:owner, :string, []}, {:slug, :string, []}],
               relationships: [],
               roles: [],
               uniques: [{[:owner, :slug], []}]
             }
    end

    test "renders a question about a delete in place of its op" do
      delete_question = fn op, values ->
        %{
          kind: :delete,
          entity_type: op.entity_type,
          op: op,
          old_clients_get: values,
          withheld_ops: []
        }
      end

      add = %{
        op: :add_attribute,
        entity_type: MyApp.Task,
        name: :name,
        type: :string,
        opts: [optional: true]
      }

      title = %{op: :delete_attribute, entity_type: MyApp.Task, name: :title}
      note = %{op: :delete_attribute, entity_type: MyApp.Task, name: :note}
      owner = %{op: :delete_relationship, entity_type: MyApp.Task, name: :owner}
      tags = %{op: :delete_relationship, entity_type: MyApp.Task, name: :tags}
      role = %{op: :delete_role, entity_type: MyApp.Task, name: :editor}
      comment = %{op: :delete_entity_type, entity_type: MyApp.Comment}

      plan = %{
        ops: [add, title, note, owner, tags, role, comment],
        questions: [
          delete_question.(title, [{:path, [:page, :title]}, :value]),
          delete_question.(note, [{:most_common, MyApp.Page, :task, :note}]),
          delete_question.(owner, [:value, nil]),
          delete_question.(tags, [[]]),
          delete_question.(comment, [[]])
        ]
      }

      expected = """
      update_entity_type MyApp.Task do
        add_attribute :name, :string, optional: true

        # RESOLVE: :title disappeared from MyApp.Task, and tabs opened before the deploy still run
        # code that reads it.
        # Write the op with one of these, then delete the resolve! line. API:
        #   delete_attribute :title, old_clients_get: page.title  - those tabs keep working and read
        #                              it where a line above moves its values, when you write that
        #                              line, with the rows that have none there hidden from them if it
        #                              was required
        #   delete_attribute :title, old_clients_get: <value or expression>  - those tabs keep working
        #                              and get this, a constant or an expression over the row's other
        #                              fields, those added above this line included, with the rows it
        #                              has no value for hidden from them if it was required
        #   delete_attribute :title  - those tabs ask the user to reload
        resolve! :delete, attribute: :title

        # RESOLVE: :note disappeared from MyApp.Task, and tabs opened before the deploy still run code
        # that reads it.
        # Write the op with one of these, then delete the resolve! line. API:
        #   delete_attribute :note, old_clients_get: fn id -> MyApp.Page |> filter(task_id == ^id) |>
        #                             most_common(note) end  - those tabs keep working and read it
        #                             where a line above moves its values, when you write that line,
        #                             with the rows that have none there hidden from them if it was
        #                             required, right only when no other MyApp.Page rows have their
        #                             task set, and what those tabs save to it is left out
        #   delete_attribute :note  - those tabs ask the user to reload
        resolve! :delete, attribute: :note

        # RESOLVE: :owner disappeared from MyApp.Task, and tabs opened before the deploy still run
        # code that reads it.
        # Write the op with one of these, then delete the resolve! line. API:
        #   delete_relationship :owner, old_clients_get: <entity or id>  - those tabs keep working and
        #                                 get this, a constant or an expression over the row's other
        #                                 fields, those added above this line included, with the rows
        #                                 it has no value for hidden from them if it was required
        #   delete_relationship :owner, old_clients_get: nil  - those tabs keep working and see it as
        #                                 empty, to pick only when the old code can't misread empty as
        #                                 meaning something
        #   delete_relationship :owner  - those tabs ask the user to reload
        resolve! :delete, relationship: :owner

        # RESOLVE: :tags disappeared from MyApp.Task, and tabs opened before the deploy still run code
        # that reads it.
        # Write the op with one of these, then delete the resolve! line. API:
        #   delete_relationship :tags, old_clients_get: []  - those tabs keep working and see none,
        #                                and what they add to it is left out
        #   delete_relationship :tags  - those tabs ask the user to reload
        resolve! :delete, relationship: :tags
        delete_role :editor
      end

      # RESOLVE: MyApp.Comment disappeared from the entity types, and tabs opened before the deploy
      # still run code that reads it.
      # Write the op with one of these, then delete the resolve! line. API:
      #   delete_entity_type MyApp.Comment, old_clients_get: []  - those tabs keep working and see
      #                                       none, and what they save to it is refused
      #   delete_entity_type MyApp.Comment  - those tabs ask the user to reload
      resolve! :delete, entity_type: MyApp.Comment
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders what old tabs can get in the menu of a rename question" do
      question = %{
        kind: :attributes,
        entity_type: MyApp.Task,
        deleted: [:city, :note],
        added: [:body],
        hints: [],
        old_clients_get: [
          city: [{:path, [:address, :city]}, :value],
          note: [{:most_common, MyApp.Address, :task, :note}, :value, nil]
        ],
        withheld_ops: []
      }

      expected_attributes = """
      update_entity_type MyApp.Task do
        # RESOLVE: :city, :note disappeared from the attributes - :body appeared.
        # Write the ops that express what happened, then delete the resolve! line. API:
        #   rename_attribute :old, :new                - the column is renamed, its data kept
        #   delete_attribute :name                     - the column and its data are dropped
        #   delete_attribute :city, old_clients_get: address.city  - the same, but tabs opened before
        #                                                the deploy keep working and read it where its
        #                                                values move, once the line moving them is
        #                                                above, with the rows that have none there
        #                                                hidden from them if it was required
        #   delete_attribute :note, old_clients_get: fn id -> MyApp.Address |> filter(task_id == ^id)
        #                                                |> most_common(note) end  - the same, but
        #                                                tabs opened before the deploy keep working
        #                                                and read it where its values move, once the
        #                                                line moving them is above, with the rows that
        #                                                have none there hidden from them if it was
        #                                                required, right only when no other
        #                                                MyApp.Address rows have their task set, and
        #                                                what those tabs save to it is left out
        #   delete_attribute :name, old_clients_get: <value or expression>  - the same, but tabs
        #                                                opened before the deploy keep working and get
        #                                                this, a constant or an expression over the
        #                                                row's other fields, with the rows it has no
        #                                                value for hidden from them if it was required
        #   delete_attribute :name, old_clients_get: nil  - the same, but tabs opened before the
        #                                                deploy keep working and see it as empty, for
        #                                                a member that was optional
        #   add_attribute :name, :type, opts           - a new column, empty for existing rows
        # After a delete without old_clients_get, those tabs ask the user to reload.
        resolve! :attributes, deleted: [:city, :note], added: [:body]
      end
      """

      assert render(%{ops: [], questions: [question]}, @module) ==
               module_text(@module, expected_attributes)

      relationships = %{
        question
        | kind: :relationships,
          deleted: [:owner, :tags],
          added: [:creator],
          old_clients_get: [owner: [:value], tags: [[]]]
      }

      rendered = render(%{ops: [], questions: [relationships]}, @module)

      assert rendered =~ "#   delete_relationship :name, old_clients_get: <entity or id>  - "
      assert rendered =~ "#   delete_relationship :name, old_clients_get: []  - "
      refute rendered =~ "old_clients_get: nil"
    end

    test "renders an entity question at the top level" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :entity_types,
            deleted: [MyApp.Draft],
            added: [MyApp.Sketch],
            hints: [{:rename, MyApp.Draft, MyApp.Sketch}],
            old_clients_get: [{MyApp.Draft, [[]]}],
            withheld_ops: []
          }
        ]
      }

      expected = """
      # RESOLVE: MyApp.Draft disappeared from the entity types - MyApp.Sketch appeared.
      # Write the ops that express what happened, then delete the resolve! line. API:
      #   rename_entity_type MyApp.Old, MyApp.New    - the table is renamed, its rows kept
      #   delete_entity_type MyApp.Old               - the table, its rows and its grants are dropped
      #   delete_entity_type MyApp.Old, old_clients_get: []  - the same, but tabs opened before the
      #                                                deploy keep working and see none
      #   create_entity_type MyApp.New do ... end    - a new table
      # After a delete without old_clients_get, those tabs ask the user to reload.
      # Looks likely: rename_entity_type MyApp.Draft, MyApp.Sketch
      resolve! :entity_types, deleted: [MyApp.Draft], added: [MyApp.Sketch]
      """

      assert render(plan, @module) == module_text(@module, expected)

      # The user entity type alone, which old tabs reload for.
      [question] = plan.questions
      without_option = %{plan | questions: [Map.delete(question, :old_clients_get)]}

      refute render(without_option, @module) =~ "old_clients_get"
    end

    test "names the deleted types old tabs can get none of when the user entity type goes too" do
      replayed = model(%{MyApp.Account => %{}, MyApp.Draft => %{}, MyApp.Note => %{}})
      current = model(%{MyApp.Member => %{}})

      rendered =
        %{replayed | user_entity_type: MyApp.Account}
        |> Diff.diff(%{current | user_entity_type: MyApp.Member})
        |> render(@module)

      assert rendered =~
               "#   delete_entity_type MyApp.Draft, old_clients_get: []  - the same, but "

      assert rendered =~
               "#   delete_entity_type MyApp.Note, old_clients_get: []  - the same, but "

      refute rendered =~ "delete_entity_type MyApp.Old, old_clients_get"
      refute rendered =~ "delete_entity_type MyApp.Account, old_clients_get"

      assert rendered =~
               "# After a delete of MyApp.Account, the user entity type, they ask for it too, " <>
                 "whatever the other\n  # deletes have."
    end

    test "names the attribute in an enum value question" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :enum_values,
            entity_type: MyApp.Task,
            attribute: :status,
            deleted: [:done],
            added: [:completed],
            hints: [{:rename, :done, :completed}],
            withheld_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Task do
        # RESOLVE: :done disappeared from the values of :status - :completed appeared.
        # Write the ops that express what happened, then delete the resolve! line. API:
        #   rename_enum_value :attr, :old, :new        - the rows holding it follow the label
        #   delete_enum_value :attr, :value            - refused while rows still hold it
        #   add_enum_value :attr, :value, opts         - before:/after: place it in the order
        # Looks likely: rename_enum_value :status, :done, :completed
        resolve! :enum_values, attribute: :status, deleted: [:done], added: [:completed]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a question without hints" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :roles,
            deleted: [MyApp.Roles.Moderator, MyApp.Roles.Legacy],
            added: [MyApp.Roles.Maintainer],
            hints: [],
            withheld_ops: []
          }
        ]
      }

      expected = """
      # RESOLVE: MyApp.Roles.Moderator, MyApp.Roles.Legacy disappeared from the roles -
      # MyApp.Roles.Maintainer appeared.
      # Write the ops that express what happened, then delete the resolve! line. API:
      #   rename_role MyApp.Old, MyApp.New           - existing grants follow the label
      #   delete_role MyApp.Old                      - the grants of that role die with it
      #   create_role MyApp.New, opts                - a new grantable role
      resolve! :roles,
        deleted: [MyApp.Roles.Moderator, MyApp.Roles.Legacy],
        added: [MyApp.Roles.Maintainer]
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders a question about the roles of an entity type with the ops of its block" do
      plan = %{
        ops: [],
        questions: [
          %{
            kind: :roles,
            entity_type: MyApp.Task,
            deleted: [:moderator],
            added: [:maintainer],
            hints: [{:rename, :moderator, :maintainer}],
            withheld_ops: []
          }
        ]
      }

      expected = """
      update_entity_type MyApp.Task do
        # RESOLVE: :moderator disappeared from the roles - :maintainer appeared.
        # Write the ops that express what happened, then delete the resolve! line. API:
        #   rename_role :old, :new                     - existing grants follow the label
        #   delete_role :name                          - the grants of that role die with it
        #   add_role :name, opts                       - a new grantable role
        # Looks likely: rename_role :moderator, :maintainer
        resolve! :roles, deleted: [:moderator], added: [:maintainer]
      end
      """

      assert render(plan, @module) == module_text(@module, expected)
    end

    test "renders the changes of what roles extend above the question about the roles" do
      old_roles = [{:editor, []}, {:owner, [extends: [:editor]]}, {:viewer, []}]

      new_roles = [
        {:maintainer, []},
        {:owner, [extends: [:maintainer]]},
        {:viewer, [granted_to: :creator]}
      ]

      old_global_roles = [
        {MyApp.Roles.Editor, []},
        {MyApp.Roles.Owner, [extends: [MyApp.Roles.Editor]]}
      ]

      new_global_roles = [
        {MyApp.Roles.Maintainer, []},
        {MyApp.Roles.Owner, [extends: [MyApp.Roles.Maintainer]]}
      ]

      replayed = %{model(%{MyApp.Task => %{roles: old_roles}}) | roles: old_global_roles}
      current = %{model(%{MyApp.Task => %{roles: new_roles}}) | roles: new_global_roles}

      draft =
        replayed
        |> Diff.diff(current)
        |> render(@module)

      lines =
        for line <- String.split(draft, "\n"),
            trimmed = String.trim(line),
            trimmed =~ ~r/^(resolve!|update_)/,
            do: trimmed

      assert lines == [
               "update_role MyApp.Roles.Owner, extends: [MyApp.Roles.Maintainer]",
               "resolve! :roles, deleted: [MyApp.Roles.Editor], added: [MyApp.Roles.Maintainer]",
               "update_entity_type MyApp.Task do",
               "update_role :owner, extends: [:maintainer]",
               "resolve! :roles, deleted: [:editor], added: [:maintainer]",
               "update_role :viewer, granted_to: :creator"
             ]

      answers = [
        {"delete_role MyApp.Roles.Editor\ncreate_role MyApp.Roles.Maintainer",
         "delete_role :editor\nadd_role :maintainer"},
        {"rename_role MyApp.Roles.Editor, MyApp.Roles.Maintainer",
         "rename_role :editor, :maintainer"}
      ]

      for {global_answer, entity_answer} <- answers do
        module = migration_module(random_module())

        draft
        |> String.replace(inspect(@module), inspect(module))
        |> String.replace(~r/resolve! :roles, deleted: \[MyApp[^\n]*/, global_answer)
        |> String.replace(~r/resolve! :roles, deleted: \[:editor[^\n]*/, entity_answer)
        |> Code.compile_string("app/migrations/20260813091522000.ex")

        assert Model.fold(replayed, module.__hologram_migration__().ops) == current
      end
    end

    test "renders text the loader reads back as the given ops" do
      ops = [
        %{op: :rename_entity_type, from: MyApp.Draft, to: MyApp.Sketch},
        %{op: :create_entity_type, entity_type: MyApp.Comment},
        %{op: :add_attribute, entity_type: MyApp.Comment, name: :body, type: :string, opts: []},
        %{op: :add_attribute, entity_type: MyApp.Comment, name: :kind, type: :string, opts: []},
        %{op: :add_unique, entity_type: MyApp.Comment, fields: [:kind, :body], opts: []},
        %{op: :delete_unique, entity_type: MyApp.Task, fields: [:kind, :slug]},
        %{
          op: :add_enum_value,
          entity_type: MyApp.Task,
          attribute: :status,
          value: :doing,
          opts: [after: :todo]
        },
        %{op: :create_role, role: MyApp.Roles.Support, opts: []},
        %{op: :update_role, role: MyApp.Roles.Support, changes: [extends: [MyApp.Roles.Staff]]},
        %{op: :delete_role_grants},
        %{op: :set_user_entity_type, entity_type: MyApp.Comment}
      ]

      loaded = compile_rendered(%{ops: ops, questions: []})

      assert Enum.map(loaded, &Map.delete(&1, :line)) == ops
    end

    test "renders a draft the loader reads back with its resolve! op" do
      question = %{
        kind: :attributes,
        entity_type: MyApp.Task,
        deleted: [:name],
        added: [:title],
        hints: [{:rename, :name, :title}],
        withheld_ops: []
      }

      loaded = compile_rendered(%{ops: [], questions: [question]})

      assert Enum.map(loaded, &Map.delete(&1, :line)) == [
               %{
                 op: :resolve!,
                 entity_type: MyApp.Task,
                 kind: :attributes,
                 payload: [deleted: [:name], added: [:title]]
               }
             ]

      assert Loader.unresolved(loaded) == loaded
    end
  end
end
