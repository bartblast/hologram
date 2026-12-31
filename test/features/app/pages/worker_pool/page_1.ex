defmodule HologramFeatureTests.WorkerPool.Page1 do
  use Hologram.Page

  import Hologram.Commons.KernelUtils, only: [inspect: 1]
  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Kernel, except: [inspect: 1]

  alias Hologram.UI.Link
  alias HologramFeatureTests.WorkerPool.Page2

  route "/worker-pool/1"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="call_functions"> Call functions </button>
      <button $click="spawn_process"> Spawn process </button>
      <Link to={Page2}>Page 2 link</Link>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  # No test clicks its button. The page's bundle has only the functions that an action or the template
  # reaches, and the tests call these ones in a worker.
  def action(:call_functions, _params, component) do
    result = [
      empty_stacktrace?(),
      local_binary(),
      monotonic_time(),
      multiply(6, 7),
      own_pid(),
      time_offset(),
      wrong_byte_size()
    ]

    put_state(component, :result, result)
  end

  def action(:spawn_process, _params, component) do
    owner = self()
    spawn(fn -> send(owner, {:from_process, multiply(6, 7)}) end)

    receive do
      {:from_process, _product} = message -> put_state(component, :result, message)
    end
  end

  def empty_stacktrace? do
    raise "my error"
  rescue
    _error -> __STACKTRACE__ == []
  end

  def local_binary, do: :erlang.term_to_binary({:my_term, 123}, [:local])

  def monotonic_time, do: :erlang.monotonic_time()

  def multiply(a, b), do: a * b

  def own_pid, do: self()

  def time_offset, do: :erlang.time_offset()

  def wrong_byte_size, do: byte_size(wrap_term(:not_a_bitstring))
end
