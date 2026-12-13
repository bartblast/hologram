defmodule Hologram.Test.LiteralMonitor do
  @moduledoc false

  # An ExUnit formatter that watches the VM's literal area, where module literals and
  # :persistent_term values live, and which the VM can't grow past its cap (the literal super
  # carrier, 1 GiB by default). It warns once the area passes 50%, 75% and 90% of the cap, with
  # what fills it and the tests running at the time. print_peak/1, an after_suite callback, prints
  # the area's peak once the formatters have printed their summary.
  #
  # Thresholds are checked against the area's peak over the VM's whole life, which no read resets,
  # so a spike between two samples isn't missed. They're also checked when a test or module
  # finishes, before it leaves the running list, so a warning names the test that passed the
  # threshold even when it finishes before the next sample. The peak since the last read would be reset by any
  # other caller of the allocator info, like :erlang.memory/0. The VM's peak includes the load
  # before the suite started, so a warning at the first sample may come from that load.
  #
  # Output goes to :user, not to Logger or :standard_error, which capture_log and
  # capture_io(:stderr) in a running test would swallow.

  use GenServer

  @default_cap 1_073_741_824

  @interval_ms 50

  @largest_terms_count 3

  @thresholds [50, 75, 90]

  @typedoc """
  The tests running, by module and name, and the modules whose setup_all may be running.
  """
  @type running :: %{tests: MapSet.t({module, atom}), modules: MapSet.t(module)}

  @typedoc """
  The literal area's use, in bytes, from one read of the allocator info.
  """
  @type area :: %{
          blocks_size: non_neg_integer,
          carriers_max_ever: non_neg_integer,
          carriers_size: non_neg_integer
        }

  @typedoc """
  The literal area's cap in bytes, tagged :read when the VM reports it or :assumed when it doesn't.
  """
  @type cap :: {:read | :assumed, pos_integer}

  @typedoc """
  What a threshold warning prints, sizes in bytes. The super carrier's use is nil when the VM
  doesn't report it.
  """
  @type sample :: %{
          area: area,
          cap: cap,
          free_segments: non_neg_integer | nil,
          largest_terms: [{term, non_neg_integer}],
          loaded_modules: non_neg_integer,
          persistent_term_count: non_neg_integer,
          persistent_term_memory: non_neg_integer,
          running: [{module, atom} | module],
          super_carrier_used: non_neg_integer | nil
        }

  @doc """
  Returns the literal area's cap: the literal super carrier's size, or 1024 MB, tagged :assumed,
  when the VM doesn't report it.
  """
  @spec cap() :: cap
  def cap do
    total =
      {:allocator, :erts_mmap}
      |> :erlang.system_info()
      |> Keyword.fetch!(:literal_mmap)
      |> Keyword.fetch!(:supercarrier)
      |> Keyword.fetch!(:sizes)
      |> Keyword.fetch!(:total)

    {:read, total}
  rescue
    _error -> {:assumed, @default_cap}
  end

  @doc """
  Returns the thresholds, in percent of the cap, that the given carriers size passes and that
  haven't been crossed yet.
  """
  @spec crossed_thresholds(non_neg_integer, pos_integer, [pos_integer]) :: [pos_integer]
  def crossed_thresholds(carriers_size, cap, crossed) do
    Enum.filter(@thresholds, fn threshold ->
      threshold not in crossed and carriers_size * 100 >= cap * threshold
    end)
  end

  @doc """
  Returns the warning printed when the literal area first passes the given threshold.
  """
  @spec format_warning(pos_integer, sample) :: String.t()
  def format_warning(threshold, sample) do
    %{area: area} = sample

    running =
      case sample.running do
        [] -> "none"
        running -> Enum.map_join(running, ", ", &format_running/1)
      end

    super_carrier =
      case sample do
        %{super_carrier_used: nil} ->
          "unknown"

        %{super_carrier_used: used, free_segments: free_segments} ->
          "used #{format_mb(used)} MB, free segments #{free_segments}"
      end

    outside_persistent_terms = max(area.blocks_size - sample.persistent_term_memory, 0)

    largest_terms =
      Enum.map_join(sample.largest_terms, "", fn {key, size} ->
        "\n    #{format_mb(size)} MB #{inspect(key, limit: 10, printable_limit: 100)}"
      end)

    # Joined with "\n", not a heredoc, whose line endings follow the checkout's, CRLF on Windows.
    Enum.join(
      [
        "",
        "Literal area passed #{threshold}% of its cap: " <>
          "carriers peak #{format_mb(area.carriers_max_ever)} MB " <>
          "(now #{format_mb(area.carriers_size)} MB), " <>
          "blocks #{format_mb(area.blocks_size)} MB, cap #{format_cap(sample.cap)}",
        "  super carrier: #{super_carrier}",
        "  persistent terms: #{sample.persistent_term_count}, " <>
          "#{format_mb(sample.persistent_term_memory)} MB",
        "  outside live persistent terms: #{format_mb(outside_persistent_terms)} MB " <>
          "(module literals and erased persistent terms not yet freed)",
        "  loaded modules: #{sample.loaded_modules}",
        "  running: #{running}",
        "  largest persistent terms:#{largest_terms}",
        ""
      ],
      "\n"
    )
  end

  @doc """
  Returns the line printed when the suite finishes.
  """
  @spec format_peak({:ok, area} | :error, cap) :: String.t()
  def format_peak({:ok, area}, cap) do
    "\nLiteral area peak: #{format_mb(area.carriers_max_ever)} MB of #{format_cap(cap)}, " <>
      "blocks now #{format_mb(area.blocks_size)} MB\n"
  end

  def format_peak(:error, cap) do
    "\nLiteral area peak: unknown, of #{format_cap(cap)}\n"
  end

  @doc """
  Returns a fresh running state, with nothing running.
  """
  @spec new_running() :: running
  def new_running, do: %{tests: MapSet.new(), modules: MapSet.new()}

  @doc """
  Prints the literal area's peak over the VM's whole life. An ExUnit.after_suite/1 callback, which
  runs once the formatters have stopped.
  """
  @spec print_peak(map) :: :ok
  def print_peak(_stats), do: IO.write(:user, format_peak(read_area(), cap()))

  @doc """
  Reads the literal area's use. Returns :error when the allocator info doesn't have the expected
  shape.
  """
  @spec read_area() :: {:ok, area} | :error
  def read_area do
    [{:instance, _id, info} | _instances] = :erlang.system_info({:allocator, :literal_alloc})
    mbcs = Keyword.fetch!(info, :mbcs)

    {:carriers_size, carriers_size, _carriers_max_since_last_read, carriers_max_ever} =
      List.keyfind(mbcs, :carriers_size, 0)

    {:size, blocks_size, _blocks_max_since_last_read, _blocks_max_ever} =
      mbcs
      |> Keyword.fetch!(:blocks)
      |> Keyword.fetch!(:literal_alloc)
      |> List.keyfind(:size, 0)

    {:ok,
     %{
       blocks_size: blocks_size,
       carriers_max_ever: carriers_max_ever,
       carriers_size: carriers_size
     }}
  rescue
    _error -> :error
  end

  @doc """
  Returns what is running: the running tests, sorted, then the started modules none of whose tests
  is running, which are in setup_all or between tests.
  """
  @spec running_list(running) :: [{module, atom} | module]
  def running_list(running) do
    test_modules = MapSet.new(running.tests, fn {module, _name} -> module end)

    modules =
      running.modules
      |> Enum.reject(&MapSet.member?(test_modules, &1))
      |> Enum.sort()

    Enum.sort(running.tests) ++ modules
  end

  @doc """
  Updates the running state with an ExUnit event.
  """
  @spec track(running, term) :: running
  def track(running, {:module_started, %ExUnit.TestModule{name: module}}) do
    %{running | modules: MapSet.put(running.modules, module)}
  end

  def track(running, {:module_finished, %ExUnit.TestModule{name: module}}) do
    %{running | modules: MapSet.delete(running.modules, module)}
  end

  def track(running, {:test_started, %ExUnit.Test{module: module, name: name}}) do
    %{running | tests: MapSet.put(running.tests, {module, name})}
  end

  def track(running, {:test_finished, %ExUnit.Test{module: module, name: name}}) do
    %{running | tests: MapSet.delete(running.tests, {module, name})}
  end

  def track(running, _event), do: running

  @impl GenServer
  def init(_opts) do
    schedule_sample()

    {:ok, %{cap: cap(), crossed: [], running: new_running()}}
  end

  @impl GenServer
  def handle_cast({finished, _test_or_module} = event, state)
      when finished in [:test_finished, :module_finished] do
    state = check(state)

    {:noreply, %{state | running: track(state.running, event)}}
  end

  def handle_cast(event, state) do
    {:noreply, %{state | running: track(state.running, event)}}
  end

  @impl GenServer
  def handle_info(:sample, state) do
    schedule_sample()

    {:noreply, check(state)}
  end

  defp check(state) do
    with {:ok, area} <- read_area(),
         [_threshold | _thresholds] = thresholds <-
           crossed_thresholds(area.carriers_max_ever, elem(state.cap, 1), state.crossed),
         {:ok, sample} <- take_sample(area, state) do
      Enum.each(thresholds, &IO.write(:user, format_warning(&1, sample)))

      %{state | crossed: state.crossed ++ thresholds}
    else
      _no_warning -> state
    end
  end

  defp format_cap({:read, bytes}), do: "#{format_mb(bytes)} MB"

  defp format_cap({:assumed, bytes}) do
    "#{format_mb(bytes)} MB (assumed, the VM reports no cap)"
  end

  defp format_mb(bytes) do
    :erlang.float_to_binary(bytes / 1_048_576, decimals: 1)
  end

  defp format_running({module, name}), do: "#{inspect(module)} #{inspect(name)}"

  defp format_running(module), do: inspect(module)

  defp largest_terms do
    word_size = :erlang.system_info(:wordsize)

    :persistent_term.get()
    |> Enum.map(fn {key, value} -> {key, :erts_debug.size(value) * word_size} end)
    |> Enum.sort_by(fn {_key, size} -> size end, :desc)
    |> Enum.take(@largest_terms_count)
  end

  defp schedule_sample, do: Process.send_after(self(), :sample, @interval_ms)

  defp super_carrier_use do
    super_carrier =
      {:allocator, :erts_mmap}
      |> :erlang.system_info()
      |> Keyword.fetch!(:literal_mmap)
      |> Keyword.fetch!(:supercarrier)

    sizes = Keyword.fetch!(super_carrier, :sizes)
    free_segments = Keyword.fetch!(super_carrier, :free_segs)

    {Keyword.fetch!(sizes, :used), Keyword.fetch!(free_segments, :used)}
  rescue
    _error -> {nil, nil}
  end

  defp take_sample(area, state) do
    {super_carrier_used, free_segments} = super_carrier_use()
    persistent_term_info = :persistent_term.info()

    {:ok,
     %{
       area: area,
       cap: state.cap,
       free_segments: free_segments,
       largest_terms: largest_terms(),
       loaded_modules: length(:code.all_loaded()),
       persistent_term_count: persistent_term_info.count,
       persistent_term_memory: persistent_term_info.memory,
       running: running_list(state.running),
       super_carrier_used: super_carrier_used
     }}
  rescue
    _error -> :error
  end
end
