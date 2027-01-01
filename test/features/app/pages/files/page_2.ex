# Reads the files that the test puts in the browser, or drops on the page.
defmodule HologramFeatureTests.Files.Page2 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/files/2"

  layout HologramFeatureTests.Components.DefaultLayout

  state :dropped, :list
  state :path, :string
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, dropped: [], path: "", result: nil)
  end

  # The path's input isn't bound to the state, since the driver clears it without an input event, and
  # the next render would bring the old path back. No label may be a substring of another - Wallaby
  # matches a button by substring.
  def template do
    ~HOLO"""
    <h1>Files / Page 2</h1>
    <div $drop="dropped" id="zone" style="width: 200px; height: 100px; background-color: lightblue;">
      Drop zone
    </div>
    <p>
      <input id="path" type="text" $change="put_path" />
    </p>
    <p>
      <button $click="change_directory"> Change directory </button>
      <button $click="check_types"> Check types </button>
      <button $click="get_info"> Get info </button>
      <button $click="get_size"> Get size </button>
      <button $click="list_folder"> List folder </button>
      <button $click="read_dropped"> Read dropped </button>
      <button $click="read_each"> Read each </button>
      <button $click="read_file"> Read file </button>
      <button $click="rescue_error"> Rescue error </button>
      <button $click="walk_dropped"> Walk dropped </button>
    </p>
    <p>
      Dropped paths: <strong id="dropped"><code>{Enum.map_join(@dropped, "\n", & &1.path)}</code></strong>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:change_directory, _params, component) do
    before = File.cwd!()
    :ok = File.cd!(component.state.path)

    put_state(component, :result, {before, File.cwd!(), File.read("a.txt")})
  end

  def action(:check_types, _params, component) do
    path = component.state.path

    put_state(component, :result, {File.exists?(path), File.regular?(path), File.dir?(path)})
  end

  def action(:dropped, params, component) do
    put_state(component, :dropped, params.event.data_transfer.files)
  end

  def action(:get_info, _params, component) do
    result =
      with {:ok, stat} <- File.stat(component.state.path, time: :posix) do
        {stat.type, stat.size, stat.access, stat.mtime}
      end

    put_state(component, :result, result)
  end

  def action(:get_size, _params, component) do
    result =
      with {:ok, stat} <- File.stat(component.state.path) do
        {:ok, stat.size}
      end

    put_state(component, :result, result)
  end

  def action(:list_folder, _params, component) do
    result =
      with {:ok, names} <- File.ls(component.state.path) do
        Enum.sort(names)
      end

    put_state(component, :result, result)
  end

  def action(:put_path, params, component) do
    put_state(component, :path, params.event.value)
  end

  def action(:read_dropped, _params, component) do
    result =
      Enum.map(component.state.dropped, fn file ->
        {Path.basename(file.path), MIME.from_path(file.path), File.read(file.path)}
      end)

    put_state(component, :result, result)
  end

  def action(:read_each, _params, component) do
    result =
      component.state.path
      |> String.split(",")
      |> Enum.map(&File.read!/1)

    put_state(component, :result, result)
  end

  def action(:read_file, _params, component) do
    put_state(component, :result, File.read(component.state.path))
  end

  def action(:rescue_error, _params, component) do
    result =
      try do
        File.read!(component.state.path)
      rescue
        error in File.Error -> {:rescued, Exception.message(error)}
      end

    put_state(component, :result, result)
  end

  def action(:walk_dropped, _params, component) do
    put_state(component, :result, Enum.flat_map(component.state.dropped, &walk(&1.path, "")))
  end

  # Gives each file and folder under the path, by its path from there.
  defp walk(root, relative_path) do
    root
    |> Path.join(relative_path)
    |> File.ls!()
    |> Enum.sort()
    |> Enum.flat_map(fn name ->
      entry_relative_path = Path.join(relative_path, name)
      entry_path = Path.join(root, entry_relative_path)

      if File.dir?(entry_path) do
        [{entry_relative_path, :folder} | walk(root, entry_relative_path)]
      else
        [{entry_relative_path, File.read!(entry_path)}]
      end
    end)
  end
end
