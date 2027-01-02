# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.CallGraph.Module91 do
  def process_debug_options(opts), do: :sys.debug_options(opts)

  def start_and_call_sys(module, fun, args) do
    {:ok, pid} = GenServer.start_link(module, nil)
    apply(:sys, fun, [pid | args])
  end

  def start_and_log_to_file(module, path) do
    {:ok, pid} = GenServer.start_link(module, nil)
    :sys.log_to_file(pid, path)
  end

  def start_and_stop(module) do
    {:ok, pid} = GenServer.start_link(module, nil)
    GenServer.stop(pid)
  end

  def start_and_trace(module) do
    {:ok, pid} = GenServer.start_link(module, nil)
    :sys.trace(pid, true)
  end

  def start_logged(module, path),
    do: GenServer.start_link(module, nil, debug: [log_to_file: path])

  def start_with_options(module, opts), do: GenServer.start_link(module, nil, opts)
end
