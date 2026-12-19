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

  test "loads the raw speed scenario" do
    path = Scenario.path("raw")
    scenario = Scenario.load(path)

    assert scenario.build == [["compile"]]
    assert scenario.database == "hologram_pages_benchmark"
    assert [%{path: "/raw", steps: [:wait_synced | steps]}] = scenario.pages
    assert {:click, "#integer-match"} in steps
    assert {:wait, "integer_match", 10} in steps
  end

  test "loads the website's scenario" do
    path = Scenario.path("hologram_website")
    scenario = Scenario.load(path)

    assert scenario.build == [["assets.setup"], ["assets.deploy"], ["compile"]]
    assert scenario.database == nil
    assert length(scenario.pages) == 87

    assert hd(scenario.pages) == %{
             path: "/",
             steps: [],
             nav_link: ~s|a[href="/docs/introduction"]|
           }

    timed = Enum.filter(scenario.pages, &Scenario.timed?/1)

    assert Enum.map(timed, & &1.path) == [
             "/",
             "/demos/bouncing-ball",
             "/demos/space-invaders",
             "/demos/svg-drawing",
             "/docs/actions",
             "/showcase/pipe-racer",
             "/ui"
           ]
  end

  test "timed?/1 says a page with steps or a nav link is timed" do
    assert Scenario.timed?(%{path: "/", steps: []})
    assert Scenario.timed?(%{path: "/", nav_link: "a"})
    refute Scenario.timed?(%{path: "/"})
  end

  test "encode_step/1 gives a step as its name and arguments" do
    assert Scenario.encode_step({:click, "#save"}) == ["click", "#save"]
    assert Scenario.encode_step({:wait, "save", 2}) == ["wait", "save", 2]
    assert Scenario.encode_step({:mouse_move, "svg", -4, 7}) == ["mouse_move", "svg", -4, 7]
    assert Scenario.encode_step(:wait_synced) == ["wait_synced"]
    assert Scenario.encode_step(:mouse_up) == ["mouse_up"]
  end

  test "encode_step/1 encodes the steps of a repeat too" do
    step = {:repeat, 1_000, [{:click, "#start"}, {:wait, "start", 1}, :mouse_up]}

    assert Scenario.encode_step(step) == [
             "repeat",
             1_000,
             [["click", "#start"], ["wait", "start", 1], ["mouse_up"]]
           ]
  end

  test "takes every kind of step", %{tmp_dir: tmp_dir} do
    steps = [
      {:click, "#a"},
      {:wait, "act", 1},
      {:key, "x"},
      :wait_synced,
      {:wait_synced, "fill"},
      {:reload, "reload"},
      {:pause, 400},
      {:mouse_down, "svg"},
      {:mouse_move, "svg", 1, -1},
      :mouse_up,
      {:repeat, 2, [{:click, "#a"}, {:wait, "act", 1}, {:mouse_down, "svg"}, :mouse_up]}
    ]

    page = %{path: "/", steps: steps, nav_link: "a"}
    path = write_scenario!(tmp_dir, inspect(%{pages: [page]}, limit: :infinity))

    assert Scenario.load(path).pages == [page]
  end

  test "raises on a pause longer than the browser part's timer can wait", %{tmp_dir: tmp_dir} do
    longest =
      write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [{:pause, 2_147_483_647}]}]}|)

    assert [%{steps: [{:pause, 2_147_483_647}]}] = Scenario.load(longest).pages

    path =
      write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [{:pause, 2_147_483_648}]}]}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} needs the steps of page /a as a list of steps, " <>
                   "see scenarios/pages.exs",
                 fn -> Scenario.load(path) end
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

  test "raises on an unknown step", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [{:wait, "act", 0}]}]}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} needs the steps of page /a as a list of steps, " <>
                   "see scenarios/pages.exs",
                 fn -> Scenario.load(path) end
  end

  test "raises on a step with an empty selector", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [{:click, ""}]}]}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} needs the steps of page /a as a list of steps, " <>
                   "see scenarios/pages.exs",
                 fn -> Scenario.load(path) end
  end

  test "raises on a step that names its measurement like one of the browser part's own", %{
    tmp_dir: tmp_dir
  } do
    for name <- ["boot render", "first load", "navigation", "fill render"] do
      path =
        write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [{:reload, "#{name}"}]}]}|)

      assert_raise ArgumentError,
                   "the scenario at #{path} needs the steps of page /a as a list of steps, " <>
                     "see scenarios/pages.exs",
                   fn -> Scenario.load(path) end
    end
  end

  test "raises on a measurement name of two kinds", %{tmp_dir: tmp_dir} do
    for steps <- [
          ~s|[{:wait_synced, "ready"}, {:reload, "ready"}]|,
          ~s|[{:wait, "ready", 1}, {:reload, "ready"}]|,
          ~s|[{:repeat, 2, [{:wait, "ready", 1}]}, {:wait_synced, "ready"}]|
        ] do
      path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: #{steps}}]}|)

      assert_raise ArgumentError,
                   "the scenario at #{path} has a measurement name of two kinds in the steps of " <>
                     "page /a",
                   fn -> Scenario.load(path) end
    end
  end

  test "takes a measurement name that steps of one kind share", %{tmp_dir: tmp_dir} do
    steps = ~s|[{:wait, "act", 1}, {:wait, "act", 2}, {:reload, "again"}, {:reload, "again"}]|
    path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: #{steps}}]}|)

    assert %{pages: [%{path: "/a"}]} = Scenario.load(path)
  end

  test "raises on a malformed repeat", %{tmp_dir: tmp_dir} do
    for step <- [
          ~s|{:repeat, 0, [{:click, "#a"}]}|,
          ~s|{:repeat, 1.5, [{:click, "#a"}]}|,
          ~s|{:repeat, 2, []}|,
          ~s|{:repeat, 2, {:click, "#a"}}|,
          ~s|{:repeat, 2, [{:click, ""}]}|,
          ~s|{:repeat, 2, [{:pause, 10}]}|,
          ~s|{:repeat, 2, [:mouse_up, {:mouse_down, "svg"}]}|,
          ~s|{:repeat, 2, [{:repeat, 2, [{:click, "#a"}]}]}|
        ] do
      path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [#{step}]}]}|)

      assert_raise ArgumentError,
                   "the scenario at #{path} needs the steps of page /a as a list of steps, " <>
                     "see scenarios/pages.exs",
                   fn -> Scenario.load(path) end
    end
  end

  test "takes the measurements a page runs once per load", %{tmp_dir: tmp_dir} do
    path =
      write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [], one_run: ["play_video"]}]}|)

    assert [%{one_run: ["play_video"]}] = Scenario.load(path).pages
  end

  test "raises when one_run isn't a list of names", %{tmp_dir: tmp_dir} do
    for one_run <- [~s|"play_video"|, "[:play_video]", ~s|[""]|] do
      path =
        write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [], one_run: #{one_run}}]}|)

      assert_raise ArgumentError,
                   "the scenario at #{path} needs one_run of page /a as a list of measurement names",
                   fn -> Scenario.load(path) end
    end
  end

  test "raises when a page's path leads to another server", %{tmp_dir: tmp_dir} do
    for page_path <- ["http://host/a", "//host/a", "/\\host/a", "/\t/host/a", "a", ""] do
      path = write_scenario!(tmp_dir, "%{pages: [%{path: #{inspect(page_path)}}]}")

      assert_raise ArgumentError,
                   "the scenario at #{path} needs each page's path to start with one slash and " <>
                     "have no backslash or whitespace",
                   fn -> Scenario.load(path) end
    end
  end

  test "raises when one_run names a measurement the browser part takes itself", %{
    tmp_dir: tmp_dir
  } do
    for name <- ["boot render", "first load", "navigation"] do
      path =
        write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", steps: [], one_run: ["#{name}"]}]}|)

      assert_raise ArgumentError,
                   "the scenario at #{path} has a measurement the browser part takes itself " <>
                     "in one_run of page /a",
                   fn -> Scenario.load(path) end
    end
  end

  test "raises when one_run names a reload or a wait for sync", %{tmp_dir: tmp_dir} do
    for step <- [~s|{:reload, "again"}|, ~s|{:wait_synced, "again"}|] do
      path =
        write_scenario!(
          tmp_dir,
          ~s|%{pages: [%{path: "/a", steps: [#{step}], one_run: ["again"]}]}|
        )

      assert_raise ArgumentError,
                   "the scenario at #{path} has a reload or a wait for sync in one_run of page /a",
                   fn -> Scenario.load(path) end
    end
  end

  test "raises when a page that isn't timed has one_run", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", one_run: ["play_video"]}]}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} has one_run on page /a, which isn't timed",
                 fn -> Scenario.load(path) end
  end

  test "raises on an unknown page key", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", step: []}]}|)

    assert_raise ArgumentError, "the scenario at #{path} has unknown keys on page /a", fn ->
      Scenario.load(path)
    end
  end

  test "raises when a nav link isn't a string", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", nav_link: :a}]}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} needs the nav link of page /a as a CSS selector",
                 fn -> Scenario.load(path) end
  end

  test "raises when a nav link is empty", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [%{path: "/a", nav_link: ""}]}|)

    assert_raise ArgumentError,
                 "the scenario at #{path} needs the nav link of page /a as a CSS selector",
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

    assert_raise ArgumentError,
                 "the scenario at #{path} needs database as a string of 1 to 61 bytes",
                 fn -> Scenario.load(path) end
  end

  test "raises when the database name is empty", %{tmp_dir: tmp_dir} do
    path = write_scenario!(tmp_dir, ~s|%{pages: [], database: ""}|)

    assert_raise ArgumentError, ~r/needs database as a string of 1 to 61 bytes/, fn ->
      Scenario.load(path)
    end
  end

  test "takes a database name only as long as Postgres keeps with a side's suffix", %{
    tmp_dir: tmp_dir
  } do
    longest = String.duplicate("d", 61)
    path = write_scenario!(tmp_dir, ~s|%{pages: [], database: "#{longest}"}|)

    assert Scenario.load(path).database == longest

    too_long_path = write_scenario!(tmp_dir, ~s|%{pages: [], database: "#{longest}d"}|)

    assert_raise ArgumentError, ~r/needs database as a string of 1 to 61 bytes/, fn ->
      Scenario.load(too_long_path)
    end
  end
end
