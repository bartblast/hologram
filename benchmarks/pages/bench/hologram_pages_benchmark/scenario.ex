defmodule HologramPagesBenchmark.Scenario do
  @moduledoc false

  # A scenario file says how to build and measure one app. It's a script returning a map:
  #
  #   pages - the pages to measure, each a map with its path, and the steps to take on each, see
  #     scenarios/pages.exs
  #   build - the mix tasks that build the app after mix deps.get, in order, each as its arguments,
  #     run with MIX_ENV=prod. Optional, just compile by default
  #   prepare - a function given the path of a side's copy of the app, which adjusts the copy for a
  #     local prod run. Optional
  #   database - the name of the app's database, when it has one. Each side's server then gets its
  #     own, the name with the side appended, through BENCH_DATABASE, and a run drops both first

  @default_build [["compile"]]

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
      is_binary(Map.get(scenario, :database, "")),
      path,
      "needs database as a string"
    )
  end

  defp validate!(_scenario, path) do
    raise ArgumentError, "the scenario at #{path} doesn't return a map"
  end

  defp check!(true, _path, _message), do: :ok

  defp check!(false, path, message) do
    raise ArgumentError, "the scenario at #{path} #{message}"
  end

  defp string_list?(list) do
    is_list(list) and list != [] and Enum.all?(list, &is_binary/1)
  end
end
