defmodule HologramPagesBenchmark.ScenarioTest do
  use ExUnit.Case, async: true

  alias HologramPagesBenchmark.Scenario

  @moduletag :tmp_dir

  defp write_scenario!(tmp_dir, source) do
    path = Path.join(tmp_dir, "scenario.exs")
    File.write!(path, source)
    path
  end

  test "loads the benchmark app's scenario" do
    path = Scenario.path("pages")
    scenario = Scenario.load(path)

    assert scenario.build == [["compile"]]
    assert scenario.database == "hologram_pages_benchmark"
    assert length(scenario.pages) == 14
    assert Enum.all?(scenario.pages, &(is_binary(&1.path) and is_list(&1.steps)))
    assert scenario.prepare.("/any/path") == :ok
  end

  test "loads the website's scenario" do
    path = Scenario.path("hologram_website")
    scenario = Scenario.load(path)

    assert scenario.build == [["assets.setup"], ["assets.deploy"], ["compile"]]
    assert scenario.database == nil
    assert length(scenario.pages) == 87
    assert hd(scenario.pages) == %{path: "/"}
  end

  test "the website's prepare turns off Sentry and the GitHub stars fetch in prod", %{
    tmp_dir: tmp_dir
  } do
    config_path = Path.join(tmp_dir, "config")
    File.mkdir_p!(config_path)
    prod_exs_path = Path.join(config_path, "prod.exs")

    File.write!(
      prod_exs_path,
      "import Config\n\nconfig :sentry, dsn: \"https://key@sentry.io/1\"\n"
    )

    scenario =
      "hologram_website"
      |> Scenario.path()
      |> Scenario.load()

    scenario.prepare.(tmp_dir)

    config = Config.Reader.read!(prod_exs_path)

    assert config[:sentry][:dsn] == nil
    assert config[:hologram_website][:fetch_github_stars?] == false
  end

  test "fills in the defaults for the keys a scenario leaves out", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, "%{pages: []}")
    scenario = Scenario.load(path)

    assert scenario.build == [["compile"]]
    assert scenario.database == nil
    assert scenario.pages == []
    assert scenario.prepare.("/any/path") == :ok
  end

  test "keeps the scenario's own prepare", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [], prepare: &{:prepared, &1}}|)

    scenario = Scenario.load(path)

    assert scenario.prepare.("/app") == {:prepared, "/app"}
  end

  test "raises when the file is missing", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "missing.exs")

    assert_raise ArgumentError, "no scenario file at #{path}", fn -> Scenario.load(path) end
  end

  test "raises when the file doesn't return a map", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, "[]")

    assert_raise ArgumentError, "the scenario at #{path} doesn't return a map", fn ->
      Scenario.load(path)
    end
  end

  test "raises when the map has no pages", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, "%{}")

    assert_raise ArgumentError, "the scenario at #{path} needs a pages list", fn ->
      Scenario.load(path)
    end
  end

  test "raises when a page has no path", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/"}, %{steps: []}]}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} needs each page as a map with its path",
                 fn -> Scenario.load(path) end
  end

  test "raises on an unknown key", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, "%{pages: [], bulid: []}")

    assert_raise ArgumentError, "the scenario at #{path} has unknown keys", fn ->
      Scenario.load(path)
    end
  end

  test "raises when a build step isn't a list of strings", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [], build: ["compile"]}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} needs build as a list of mix task argument lists",
                 fn -> Scenario.load(path) end
  end

  test "raises when prepare doesn't take one argument", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [], prepare: fn -> :ok end}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} needs prepare as a function of the app copy's path",
                 fn -> Scenario.load(path) end
  end

  test "raises when database isn't a string", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [], database: :db}|)

    assert_raise ArgumentError, "the scenario at #{path} needs database as a string", fn ->
      Scenario.load(path)
    end
  end
end
