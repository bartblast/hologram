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
      atom_exists?(1),
      empty_stacktrace?(),
      local_binary(),
      make_atom(1),
      monotonic_time(),
      multiply(6, 7),
      own_pid(),
      put_shared_values(1),
      shared_values(),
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

  def atom_exists?(number) do
    is_atom(String.to_existing_atom("worker_pool_atom_#{number}"))
  rescue
    ArgumentError -> false
  end

  def empty_stacktrace? do
    raise "my error"
  rescue
    _error -> __STACKTRACE__ == []
  end

  def local_binary, do: :erlang.term_to_binary({:my_term, 123}, [:local])

  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  def make_atom(number), do: String.to_atom("worker_pool_atom_#{number}")

  def monotonic_time, do: :erlang.monotonic_time()

  def multiply(a, b), do: a * b

  def own_pid, do: self()

  def put_shared_values(number) do
    Application.put_env(:hologram_feature_tests, :worker_pool, number)
    System.put_env("WORKER_POOL", Integer.to_string(number))
    :persistent_term.put(:worker_pool, number)
  end

  def shared_values do
    {
      Application.get_env(:hologram_feature_tests, :worker_pool),
      System.get_env("WORKER_POOL"),
      :persistent_term.get(:worker_pool, nil)
    }
  end

  def time_offset, do: :erlang.time_offset()

  def wrong_byte_size, do: byte_size(wrap_term(:not_a_bitstring))
end
