defmodule Hologram.DB.MapperAppRootTest do
  # Not async, because Mix.Project.in_project/4 changes the global Mix project stack.
  use Hologram.Test.BasicCase, async: false

  import Hologram.DB.Mapper

  # The project atom is the same for every app name, because Mix caches the loaded project under it
  # and loading the fixture under another one would redefine its module with a warning.
  defp in_app(app, fun) do
    umbrella_dir = Path.join(@fixtures_dir, "umbrella")

    Mix.Project.in_project(:umbrella_fixture, umbrella_dir, [app: app], fn _module -> fun.() end)
  end

  defp table_name_in_app(app, entity_type) do
    in_app(app, fn -> table_name(entity_type) end)
  end

  describe "table_name/1" do
    test "strips the conventional root" do
      assert table_name_in_app(:my_api, MyApi.Project) == "project"
    end

    test "strips a root with an acronym at the end" do
      assert table_name_in_app(:my_api, MyAPI.Project) == "project"
      assert table_name_in_app(:acme_crm, AcmeCRM.Project) == "project"
    end

    test "strips a root with capitals inside a word" do
      assert table_name_in_app(:github_clone, GitHubClone.Project) == "project"
    end

    test "strips a root with an acronym before a version" do
      assert table_name_in_app(:my_api_v2, MyAPIv2.Project) == "project"
    end

    test "strips a root with a number" do
      assert table_name_in_app(:my_app_2, MyApp2.Project) == "project"
    end

    test "keeps the full path for another root" do
      assert table_name_in_app(:my_api, LibKanban.Task) == "lib_kanban_task"
    end

    test "keeps the full path for another root starting with the app's root" do
      assert table_name_in_app(:my_api, MyAPIClient.Project) == "my_api_client_project"
    end

    test "keeps the name of a module that is only the root" do
      assert table_name_in_app(:my_api, MyAPI) == "my_api"
    end
  end

  describe "validate_table_names!/1" do
    test "rejects modules whose roots differ only in letter case" do
      expected_msg =
        normalize_newlines("""
        colliding table names - rename modules so that every entity type derives a unique table name:
          * table name "project" is derived from MyAPI.Project, MyApi.Project\
        """)

      assert_error Hologram.CompileError, expected_msg, fn ->
        in_app(:my_api, fn -> validate_table_names!([MyAPI.Project, MyApi.Project]) end)
      end
    end
  end
end
