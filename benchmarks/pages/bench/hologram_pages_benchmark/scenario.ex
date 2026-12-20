defmodule HologramPagesBenchmark.Scenario do
  @moduledoc false

  # A scenario file says how to build and measure one app. It's a script returning a map:
  #
  #   pages - the pages to measure, each a map with its path. A page with steps or a nav link, a CSS
  #     selector, is timed too: on each load its steps run, then its nav link is clicked when it
  #     has one. The nav link must navigate inside the app, like a Hologram link: one that loads a
  #     new document fails the run. See scenarios/pages.exs for the steps. A page's one_run
  #     optionally lists the measurements its steps can take only once per load and that are too
  #     small to judge by one run, like an action that a page runs once. They're reported without a
  #     verdict. A load that takes one any other number of times fails the run, so no other
  #     measurement loses its verdict by mistake. The browser part's own, like the first load, can't
  #     be listed, and neither can a named reload or wait for sync. A load has to leave the database
  #     as it found it, so a page mustn't write while it boots, and steps that write have to undo
  #     it. All loads of a side share its database, the ones that measure the bundles and warm up
  #     included
  #   build - the mix tasks that build the app after mix deps.get, in order, each as its arguments,
  #     run with MIX_ENV=prod. Optional, just compile by default
  #   prepare - a function given the path of a side's copy of the app, which adjusts the copy for a
  #     local prod run. It mustn't write through a symlink to a folder, which can lead to the
  #     original. Optional
  #   database - the name of the app's database, when it has one. Each side's server then gets its
  #     own, the name with _a or _b appended, through BENCH_DATABASE, and a run drops both first.
  #     The app must use the Postgres on localhost with the postgres user, where the run drops them.
  #     At most 61 bytes, since Postgres cuts a name to 63 and would then drop another database

  @default_build [["compile"]]

  # The measurements the browser part takes itself, once per load.
  @browser_measurements ["boot render", "first load", "navigation"]

  # The longest the browser part's timer can wait. It ends at once for a longer time.
  @max_pause_ms 2_147_483_647

  # What Postgres keeps of a name, less the side's suffix.
  @max_database_bytes 61

  @type step ::
          {:click, String.t()}
          | {:wait, String.t(), pos_integer}
          | {:key, String.t()}
          | :wait_synced
          | {:wait_synced, String.t()}
          | {:reload, String.t()}
          | {:pause, pos_integer}
          | {:mouse_down, String.t()}
          | {:mouse_move, String.t(), integer, integer}
          | :mouse_up
          | {:repeat, pos_integer, [step]}

  @keys [:build, :database, :pages, :prepare]

  @doc """
  Returns the path of the scenario file with the given name, from the scenarios folder.
  """
  @spec path(String.t()) :: String.t()
  def path(name) do
    Path.expand("scenarios/#{name}.exs")
  end

  @doc """
  Loads the scenario file at the given path and returns its map, with the defaults for the keys it
  leaves out. Raises when the file is missing or its map is malformed.
  """
  @spec load(String.t()) :: %{
          build: [[String.t()]],
          database: String.t() | nil,
          pages: [map],
          prepare: (String.t() -> any)
        }
  def load(path) do
    if !File.regular?(path) do
      raise ArgumentError, "no scenario file at #{path}"
    end

    {scenario, _binding} = Code.eval_file(path)

    validate!(scenario, path)

    %{
      build: Map.get(scenario, :build, @default_build),
      database: Map.get(scenario, :database),
      pages: Map.fetch!(scenario, :pages),
      prepare: Map.get(scenario, :prepare, fn _app_path -> :ok end)
    }
  end

  defp validate!(scenario, path) when is_map(scenario) do
    check!(Map.keys(scenario) -- @keys == [], path, "has unknown keys")
    pages = Map.get(scenario, :pages)
    check!(is_list(pages), path, "needs a pages list")

    check!(
      Enum.all?(pages, &(is_map(&1) and is_binary(Map.get(&1, :path)))),
      path,
      "needs each page as a map with its path"
    )

    check!(
      Enum.all?(pages, &page_path?(&1.path)),
      path,
      "needs each page's path to start with one slash and have no backslash or whitespace"
    )

    Enum.each(pages, &validate_page!(&1, path))

    build = Map.get(scenario, :build, @default_build)

    check!(
      is_list(build) and build != [] and Enum.all?(build, &string_list?/1),
      path,
      "needs build as a list of mix task argument lists"
    )

    check!(
      is_function(Map.get(scenario, :prepare, & &1), 1),
      path,
      "needs prepare as a function of the app copy's path"
    )

    check!(
      not Map.has_key?(scenario, :database) or database_name?(scenario.database),
      path,
      "needs database as a string of 1 to #{@max_database_bytes} bytes"
    )
  end

  defp validate!(_scenario, path) do
    raise ArgumentError, "the scenario at #{path} doesn't return a map"
  end

  defp validate_page!(page, path) do
    check!(
      Map.keys(page) -- [:nav_link, :one_run, :path, :steps] == [],
      path,
      "has unknown keys on page #{page.path}"
    )

    steps = Map.get(page, :steps, [])

    check!(
      is_list(steps) and Enum.all?(steps, &valid_step?/1),
      path,
      "needs the steps of page #{page.path} as a list of steps, see scenarios/pages.exs"
    )

    # The browser part keeps one kind of time per name, and would fail only after the builds.
    check!(
      one_kind_per_name?(steps),
      path,
      "has a measurement name of two kinds in the steps of page #{page.path}"
    )

    check!(
      text?(Map.get(page, :nav_link, "-")),
      path,
      "needs the nav link of page #{page.path} as a CSS selector"
    )

    one_run = Map.get(page, :one_run, [])

    check!(
      is_list(one_run) and Enum.all?(one_run, &text?/1),
      path,
      "needs one_run of page #{page.path} as a list of measurement names"
    )

    check!(
      Enum.all?(one_run, &(&1 not in @browser_measurements)),
      path,
      "has a measurement the browser part takes itself in one_run of page #{page.path}"
    )

    # Their verdict is the point of them, while an action can be too small to judge.
    step_names =
      for {kind, name} <- Enum.flat_map(steps, &step_names/1), kind != :action, do: name

    check!(
      Enum.all?(one_run, &(&1 not in step_names)),
      path,
      "has a reload or a wait for sync in one_run of page #{page.path}"
    )

    check!(
      one_run == [] or timed?(page),
      path,
      "has one_run on page #{page.path}, which isn't timed"
    )
  end

  @doc """
  Returns whether the given page, as the scenario gives it, is timed.
  """
  @spec timed?(map) :: boolean
  def timed?(page), do: Map.has_key?(page, :steps) or Map.has_key?(page, :nav_link)

  @doc """
  Returns the given step as the browser part takes it: a list of the step's name and its
  arguments, the steps of a repeat encoded the same way.
  """
  @spec encode_step(step) :: list
  def encode_step(step) when is_atom(step), do: [Atom.to_string(step)]

  def encode_step({:repeat, times, steps}) do
    ["repeat", times, Enum.map(steps, &encode_step/1)]
  end

  def encode_step(step) when is_tuple(step) do
    [name | args] = Tuple.to_list(step)
    [Atom.to_string(name) | args]
  end

  defp check!(true, _path, _message), do: :ok

  defp check!(false, path, message) do
    raise ArgumentError, "the scenario at #{path} #{message}"
  end

  defp valid_step?({:click, selector}), do: text?(selector)

  defp valid_step?({:wait, action, total}),
    do: text?(action) and is_integer(total) and total > 0

  defp valid_step?({:key, key}), do: text?(key)
  defp valid_step?(:wait_synced), do: true
  defp valid_step?({:wait_synced, name}), do: measurement_name?(name)
  defp valid_step?({:reload, name}), do: measurement_name?(name)
  defp valid_step?({:pause, ms}), do: ms in 1..@max_pause_ms
  defp valid_step?({:mouse_down, selector}), do: text?(selector)

  defp valid_step?({:mouse_move, selector, dx, dy}),
    do: text?(selector) and is_integer(dx) and is_integer(dy)

  defp valid_step?(:mouse_up), do: true

  defp valid_step?({:repeat, times, steps}) do
    is_integer(times) and times > 0 and is_list(steps) and steps != [] and
      Enum.all?(steps, &(repeatable_step?(&1) and valid_step?(&1))) and presses_first?(steps)
  end

  defp valid_step?(_step), do: false

  # Whether no name stands for two of an action, a synced event and a reload.
  defp one_kind_per_name?(steps) do
    names =
      steps
      |> Enum.flat_map(&step_names/1)
      |> Enum.uniq()
      |> Enum.map(fn {_kind, name} -> name end)

    names == Enum.uniq(names)
  end

  defp step_names({:wait, action, _total}), do: [{:action, action}]

  defp step_names({kind, name}) when kind in [:reload, :wait_synced], do: [{kind, name}]

  defp step_names({:repeat, _times, steps}), do: Enum.flat_map(steps, &step_names/1)

  defp step_names(_step), do: []

  # The steps the browser part can run inside the page.
  defp repeatable_step?({:click, _selector}), do: true
  defp repeatable_step?({:wait, _action, _total}), do: true
  defp repeatable_step?({:mouse_down, _selector}), do: true
  defp repeatable_step?(:mouse_up), do: true
  defp repeatable_step?(_step), do: false

  # A repeat releases the mouse where its own last press was.
  defp presses_first?(steps) do
    steps
    |> Enum.take_while(&(not match?({:mouse_down, _selector}, &1)))
    |> Enum.all?(&(&1 != :mouse_up))
  end

  # A path that starts with two slashes names another host when it's resolved against the server's
  # URL. A browser takes a backslash as a slash and drops tabs and newlines first.
  defp page_path?(path), do: path =~ ~r"\A/(?!/)[^\\\s]*\z"

  defp database_name?(name), do: text?(name) and byte_size(name) <= @max_database_bytes

  # A name a step gives its measurement mustn't be one the browser part gives its own.
  defp measurement_name?(name) do
    text?(name) and name not in @browser_measurements and
      not String.ends_with?(name, " render")
  end

  defp text?(value), do: is_binary(value) and value != ""

  defp string_list?(list) do
    is_list(list) and list != [] and Enum.all?(list, &is_binary/1)
  end
end
