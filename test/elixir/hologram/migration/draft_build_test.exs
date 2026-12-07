defmodule Hologram.Migration.DraftBuildTest do
  # async: false - the build env is Mix's, one for the whole VM, and these tests change it.
  use Hologram.Test.BasicCase, async: false

  alias Hologram.Migration.Loader

  @unresolved_body "resolve! :entity_types, deleted: [MyApp.Gone], added: [MyApp.Came]"

  setup do
    env = Mix.env()

    on_exit(fn -> Mix.env(env) end)
  end

  # Gives the modules an application spec, so Hologram.Reflection lists them as migrations.
  defp load_app_with_module(app, modules) do
    spec =
      {:application, app,
       applications: [:hologram],
       description: ~c"fixture",
       modules: List.wrap(modules),
       registered: [],
       vsn: ~c"0.0.0"}

    :ok = :application.load(spec)

    on_exit(fn -> :application.unload(app) end)
  end

  test "refuses an unresolved migration in a prod build" do
    Mix.env(:prod)

    expected_msg =
      normalize_newlines("""
      the migrations have unanswered questions, and a prod build refuses them:
        app/migrations/20260813091522000.ex:4 - :entity_types
      Write the ops that express what happened, delete the resolve! lines, then run mix holo.gen.migration.\
      """)

    assert_error Hologram.CompileError, expected_msg, fn ->
      compile_migration("20260813091522000", @unresolved_body)
    end
  end

  test "refuses an unresolved migration whose resolve! line sits in an entity type block, in any build but dev and test" do
    Mix.env(:staging)

    body = """
    update_entity_type MyApp.Task do
      resolve! :fill, attributes: [:title]
    end
    """

    expected_msg =
      normalize_newlines("""
      the migrations have unanswered questions, and a staging build refuses them:
        app/migrations/20260813091522000.ex:5 - :fill
      Write the ops that express what happened, delete the resolve! lines, then run mix holo.gen.migration.\
      """)

    assert_error Hologram.CompileError, expected_msg, fn ->
      compile_migration("20260813091522000", body)
    end
  end

  test "compiles an unresolved migration in a dev build" do
    Mix.env(:dev)

    module = compile_migration("20260813091522000", @unresolved_body)

    assert [%{op: :resolve!}] = module.__hologram_migration__().ops
  end

  test "compiles an unresolved migration in a test build" do
    Mix.env(:test)

    module = compile_migration("20260813091522000", @unresolved_body)

    assert [%{op: :resolve!}] = module.__hologram_migration__().ops
  end

  test "compiles a resolved migration in a prod build" do
    Mix.env(:prod)

    module = compile_migration("20260813091522000", "create_entity_type MyApp.Task")

    assert [%{op: :create_entity_type}] = module.__hologram_migration__().ops
  end

  test "refuses an unresolved migration compiled in a dev build in a prod build that reuses its beam" do
    Mix.env(:dev)

    module = compile_migration("20260813091522000", @unresolved_body)

    load_app_with_module(:hologram_draft_build_reused_beam_fixture_app, module)

    expected_msg =
      normalize_newlines("""
      the migrations have unanswered questions, and a prod build refuses them:
        app/migrations/20260813091522000.ex:4 - :entity_types
      Write the ops that express what happened, delete the resolve! lines, then run mix holo.gen.migration.\
      """)

    assert_error Hologram.CompileError, expected_msg, fn ->
      Loader.validate_project_resolved!(:prod)
    end
  end

  test "accepts an unresolved migration compiled in a dev build in a dev build that reuses its beam" do
    Mix.env(:dev)

    module = compile_migration("20260813091522000", @unresolved_body)

    load_app_with_module(:hologram_draft_build_dev_beam_fixture_app, module)

    assert Loader.validate_project_resolved!(:dev) == :ok
  end

  test "compiles the migration draft in a dev build" do
    Mix.env(:dev)

    module = compile_migration("draft", "create_entity_type MyApp.Task")

    assert module.__hologram_migration__().version == :draft
  end

  test "compiles the migration draft in a test build" do
    Mix.env(:test)

    module = compile_migration("draft", "create_entity_type MyApp.Task")

    assert module.__hologram_migration__().version == :draft
  end

  test "refuses the migration draft in a prod build" do
    Mix.env(:prod)

    expected_msg =
      "app/migrations/draft.ex is a migration draft - finalize it with " <>
        "mix holo.gen.migration --finalize"

    assert_error Hologram.CompileError, expected_msg, fn ->
      compile_migration("draft", "create_entity_type MyApp.Task")
    end
  end

  test "refuses an unresolved migration draft in a prod build as a draft" do
    Mix.env(:prod)

    assert_raise Hologram.CompileError, ~r/is a migration draft/, fn ->
      compile_migration("draft", @unresolved_body)
    end
  end

  test "refuses the migration draft compiled in a dev build in a prod build that reuses its beam" do
    Mix.env(:dev)

    module = compile_migration("draft", "create_entity_type MyApp.Task")

    load_app_with_module(:hologram_draft_build_reused_draft_fixture_app, module)

    expected_msg =
      "app/migrations/draft.ex is a migration draft - finalize it with " <>
        "mix holo.gen.migration --finalize"

    assert_error Hologram.CompileError, expected_msg, fn ->
      Loader.validate_project_no_draft!(:prod)
    end
  end

  test "accepts the migration draft compiled in a dev build in a dev build that reuses its beam" do
    Mix.env(:dev)

    module = compile_migration("draft", "create_entity_type MyApp.Task")

    load_app_with_module(:hologram_draft_build_dev_draft_fixture_app, module)

    assert Loader.validate_project_no_draft!(:dev) == :ok
  end

  test "leaves the migration draft out of the project's migrations, and returns it as the draft" do
    Mix.env(:dev)

    finalized = compile_migration("20260813091522000", "create_entity_type MyApp.Task")
    draft = compile_migration("draft", "create_entity_type MyApp.Note")

    load_app_with_module(:hologram_draft_build_list_fixture_app, [finalized, draft])

    assert [%{module: ^finalized}] = Loader.list!()
    assert %{version: :draft, module: ^draft} = Loader.draft()
  end

  test "returns nil as the draft of a project with no migration draft" do
    assert Loader.draft() == nil
  end
end
