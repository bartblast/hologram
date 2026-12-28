defmodule HologramFeatureTests.FileErrorsPage do
  use Hologram.Page

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]

  route "/file-errors"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # The result isn't inspected, so that only the actions can bring formatting code into the bundle.
  def template do
    ~HOLO"""
    <p>
      <button $click={:show_message, reason: :enoent}> Missing file </button>
      <button $click={:show_message, reason: :eacces}> No permission </button>
      <button $click={:show_message, reason: :my_reason}> Unknown reason </button>
      <button $click="expand_path"> Expand path </button>
    </p>
    <p>Result:</p>
    <pre id="result">{@result}</pre>
    """
  end

  def action(:expand_path, _params, component) do
    result =
      try do
        "my_dir/my_file.txt"
        |> wrap_term()
        |> Path.expand()
      rescue
        error in File.Error -> "File.Error: " <> File.Error.message(error)
      end

    put_state(component, :result, result)
  end

  def action(:show_message, params, component) do
    error = %File.Error{action: "read file", path: "my_file.txt", reason: params.reason}

    put_state(component, :result, File.Error.message(error))
  end
end
