# Writes, makes and deletes files in the browser. Each result names its action and path, so a test can't
# take the result of an earlier action for the one it waits for.
defmodule HologramFeatureTests.Files.WritePage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  route "/files/write"

  layout HologramFeatureTests.Components.DefaultLayout

  state :content, :string
  state :path, :string
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, content: "", path: "", result: nil)
  end

  # The inputs aren't bound to the state, for the reason given in Page2.
  def template do
    ~HOLO"""
    <h1>Files / Write</h1>
    <p>
      <input id="path" type="text" $change="put_path" />
      <input id="content" type="text" $change="put_content" />
    </p>
    <p>
      <button $click={:append_lines, name: "first", other: "second"}> Append as first </button>
      <button $click={:append_lines, name: "second", other: "first"}> Append as second </button>
      <button $click="delete_file"> Delete file </button>
      <button $click="delete_folder"> Delete folder </button>
      <button $click="delete_tree"> Delete tree </button>
      <button $click="get_time"> Get time </button>
      <button $click="list_folder"> List folder </button>
      <button $click="make_folders"> Make folders </button>
      <button $click="read_file"> Read file </button>
      <button $click="read_lines"> Read lines </button>
      <button $click="write_file"> Write file </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # Starts to append only when the other tab is about to do it too, so the two run at the same time.
  def action(:append_lines, params, component) do
    path = component.state.path

    File.write!("#{params.name}_ready", "")
    wait_for_file("#{params.other}_ready")

    Enum.each(1..20, &File.write!(path, "#{params.name} #{&1}\n", [:append]))

    put_result(component, :append_lines, :ok)
  end

  def action(:delete_file, _params, component) do
    put_result(component, :delete_file, File.rm(component.state.path))
  end

  def action(:delete_folder, _params, component) do
    put_result(component, :delete_folder, File.rmdir(component.state.path))
  end

  def action(:delete_tree, _params, component) do
    result =
      with {:ok, paths} <- File.rm_rf(component.state.path) do
        {:ok, Enum.sort(paths)}
      end

    put_result(component, :delete_tree, result)
  end

  def action(:get_time, _params, component) do
    result =
      with {:ok, stat} <- File.stat(component.state.path, time: :posix) do
        {:ok, stat.mtime}
      end

    put_result(component, :get_time, result)
  end

  def action(:list_folder, _params, component) do
    result =
      with {:ok, names} <- File.ls(component.state.path) do
        {:ok, Enum.sort(names)}
      end

    put_result(component, :list_folder, result)
  end

  def action(:make_folders, _params, component) do
    put_result(component, :make_folders, File.mkdir_p(component.state.path))
  end

  def action(:put_content, params, component) do
    put_state(component, :content, params.event.value)
  end

  def action(:put_path, params, component) do
    put_state(component, :path, params.event.value)
  end

  def action(:read_file, _params, component) do
    put_result(component, :read_file, File.read(component.state.path))
  end

  def action(:read_lines, _params, component) do
    lines =
      component.state.path
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.sort()

    put_result(component, :read_lines, lines)
  end

  def action(:write_file, _params, component) do
    put_result(component, :write_file, File.write(component.state.path, component.state.content))
  end

  defp put_result(component, name, result) do
    put_state(component, :result, {name, component.state.path, result})
  end

  defp wait_for_file(path) do
    unless File.exists?(path) do
      wait_for_file(path)
    end
  end
end
