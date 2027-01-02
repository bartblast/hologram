# Reads files in parts. Each result names its action, so a test can't take the result of an earlier action
# for the one it waits for.
defmodule HologramFeatureTests.Files.StreamPage do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.DB

  route "/files/stream"

  layout HologramFeatureTests.Components.DefaultLayout

  state :dropped, :list
  state :path, :string
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, dropped: [], path: "", result: nil)
  end

  # The input isn't bound to the state, for the reason given in Page2.
  def template do
    ~HOLO"""
    <h1>Files / Stream</h1>
    <div $drop="dropped" id="zone" style="width: 200px; height: 100px; background-color: lightblue;">
      Drop zone
    </div>
    <p>
      <input id="path" type="text" $change="put_path" />
    </p>
    <p>
      <button $click="count_parts"> Count parts </button>
      <button $click="measure"> Measure </button>
      <button $click="open_file"> Open file </button>
      <button $click="rescue_error"> Rescue error </button>
      <button $click="stream_bytes"> Stream bytes </button>
      <button $click="stream_in_transaction"> Stream in transaction </button>
      <button $click="stream_lines"> Stream lines </button>
      <button $click="stream_with_modes"> Stream with modes </button>
      <button $click="take_lines"> Take lines </button>
    </p>
    <p>
      Dropped paths: <strong id="dropped"><code>{Enum.map_join(@dropped, "\n", & &1.path)}</code></strong>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:count_parts, _params, component) do
    path = component.state.path
    lines = File.stream!(path)
    parts = File.stream!(path, 4)

    put_result(component, :count_parts, {Enum.count(lines), Enum.count(parts)})
  end

  def action(:dropped, params, component) do
    put_state(component, :dropped, params.event.data_transfer.files)
  end

  # Gives the number of parts, their bytes together and the last part's end.
  def action(:measure, _params, component) do
    result =
      component.state.path
      |> File.stream!(65_536)
      |> Enum.reduce({0, 0, nil}, fn part, {count, size, _last} ->
        {count + 1, size + byte_size(part), binary_part(part, byte_size(part), -4)}
      end)

    put_result(component, :measure, result)
  end

  def action(:open_file, _params, component) do
    put_result(component, :open_file, File.open(component.state.path))
  end

  def action(:put_path, params, component) do
    put_state(component, :path, params.event.value)
  end

  def action(:rescue_error, _params, component) do
    result =
      try do
        component.state.path
        |> File.stream!()
        |> Enum.to_list()
      rescue
        error in File.Error -> {:rescued, Exception.message(error)}
      end

    put_result(component, :rescue_error, result)
  end

  def action(:stream_bytes, _params, component) do
    parts =
      component.state.path
      |> File.stream!(4)
      |> Enum.to_list()

    put_result(component, :stream_bytes, parts)
  end

  def action(:stream_in_transaction, _params, component) do
    path = component.state.path
    result = DB.transaction(fn -> {:ok, Enum.to_list(File.stream!(path))} end)

    put_result(component, :stream_in_transaction, result)
  end

  def action(:stream_lines, _params, component) do
    lines =
      component.state.path
      |> File.stream!()
      |> Enum.to_list()

    put_result(component, :stream_lines, lines)
  end

  def action(:stream_with_modes, _params, component) do
    path = component.state.path

    result =
      {stream_lines(path, [:trim_bom]), stream_lines(path, [:trim_bom, read_offset: 2]),
       stream_lines(path, [:trim_bom, read_ahead: false])}

    put_result(component, :stream_with_modes, result)
  end

  def action(:take_lines, _params, component) do
    lines =
      component.state.path
      |> File.stream!()
      |> Stream.map(&String.trim_trailing/1)
      |> Enum.take(2)

    put_result(component, :take_lines, lines)
  end

  defp put_result(component, name, result) do
    put_state(component, :result, {name, result})
  end

  defp stream_lines(path, modes) do
    path
    |> File.stream!(modes)
    |> Enum.to_list()
  end
end
