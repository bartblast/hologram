defmodule Hologram.Migration.CheckerTest do
  # async: false - the green path shadow-verifies against the scratch database, a
  # per-suite singleton (the configured name + "_shadow").
  #
  # The tests tagged :database are the ones that shadow-verify: the verifier opens its own
  # connection to the server, so they need one, whatever the suite booted.
  use Hologram.Test.BasicCase, async: false

  import Hologram.Migration.Checker

  alias Hologram.Entity.Model
  alias Hologram.Migration.Loader

  defp history(files) do
    files
    |> Enum.map(fn {version, body} -> compile_migration(version, body) end)
    |> Loader.from_modules!()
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

  describe "check!/3" do
    @tag :database
    test "passes a resolved history producing the model" do
      contents = """
      create_entity_type MyApp.Task do
        add_attribute :title, :string
      end
      """

      migrations = history([{"20260813091522000", contents}])
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      assert check!(migrations, nil, current) == :ok
    end

    test "refuses a migration draft first" do
      [draft] = history([{"draft", "create_entity_type MyApp.Task"}])
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      expected_msg =
        "app/migrations/draft.ex is a migration draft - finalize it with " <>
          "mix holo.gen.migration --finalize before merging"

      assert_error RuntimeError, expected_msg, fn ->
        check!([], draft, current)
      end
    end

    test "refuses a draft file in the migrations directory that defines no draft module" do
      dir = Path.join(System.tmp_dir!(), "checker_test_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      path = Path.join(dir, "draft.ex")
      File.write!(path, "")
      on_exit(fn -> File.rm_rf!(dir) end)

      expected_msg =
        "#{Path.relative_to_cwd(path)} is a migration draft that defines " <>
          "no draft module - restore its draft module and finalize it with mix holo.gen.migration " <>
          "--finalize, or delete it, before merging"

      assert_error RuntimeError, expected_msg, fn ->
        check!([], nil, Model.empty(), dir: dir)
      end
    end

    test "refuses a migration still holding resolve! ops" do
      contents = """
      update_entity_type MyApp.Task do
        resolve! :attributes, deleted: [:name], added: [:title]
      end
      """

      migrations = history([{"20260813091522000", contents}])
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      expected_msg =
        normalize_newlines("""
        the migrations have unanswered questions:
          app/migrations/20260813091522000.ex:5 - :attributes
        Write the ops that express what happened, delete the resolve! lines, then run mix holo.gen.migration.\
        """)

      assert_error RuntimeError, expected_msg, fn -> check!(migrations, nil, current) end
    end

    test "refuses a history not covering the model" do
      contents = """
      create_entity_type MyApp.Task do
        add_attribute :name, :string
      end
      """

      migrations = history([{"20260813091522000", contents}])
      current = model(%{MyApp.Task => %{attributes: [{:title, :string, []}]}})

      expected_msg =
        "migration history does not produce this data model - " <>
          "1 data model change has no migration (MyApp.Task) - run mix holo.gen.migration"

      assert_error RuntimeError, expected_msg, fn -> check!(migrations, nil, current) end
    end

    @tag :database
    test "refuses a history that cannot build the model's schema" do
      create_contents = """
      create_entity_type MyApp.Tag

      create_entity_type MyApp.Task do
        add_relationship :tags, [MyApp.Tag]
      end
      """

      narrow_contents = """
      update_entity_type MyApp.Task do
        update_relationship :tags, type: MyApp.Tag
      end
      """

      migrations =
        history([{"20260813091522000", create_contents}, {"20260813091523000", narrow_contents}])

      current =
        model(%{
          MyApp.Tag => %{},
          MyApp.Task => %{relationships: [{:tags, MyApp.Tag, []}]}
        })

      expected_msg =
        "changing relationship :tags on MyApp.Task from to-many to to-one is not " <>
          "supported - a row holding several targets has no one target to keep - " <>
          "delete the relationship and add it with the new cardinality, or write " <>
          "the migration that picks the survivors"

      assert_error Hologram.CompileError, expected_msg, fn ->
        check!(migrations, nil, current)
      end
    end
  end
end
