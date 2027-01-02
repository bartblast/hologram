defmodule HologramFeatureTests.LogHandlersPage do
  use Hologram.Page

  require Logger

  alias HologramFeatureTests.CrashServerFixture
  alias HologramFeatureTests.LogHandlerFixture

  route "/log-handlers"

  layout HologramFeatureTests.Components.DefaultLayout

  state :log_in_template?, :boolean
  state :result, :any

  def init(_params, component, _server) do
    put_state(component, log_in_template?: false, result: nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="add_handler"> Add handler </button>
      <button $click="crash_gen_server"> Crash GenServer </button>
      <button $click="log_in_action"> Log in action </button>
      <button $click="log_in_template"> Log in template </button>
      <button $click="read_texts"> Read texts </button>
      <button $click="remove_handler"> Remove handler </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    {%if @log_in_template?}
      <p id="logged_in_template">{log_from_template()}</p>
    {/if}
    """
  end

  def action(:add_handler, _params, component) do
    put_state(component, :result, {:added, LogHandlerFixture.add()})
  end

  def action(:crash_gen_server, _params, component) do
    {:ok, pid} = GenServer.start(CrashServerFixture, :my_state)
    ref = Process.monitor(pid)
    GenServer.cast(pid, {:crash, :my_value})

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> put_state(component, :result, :crashed)
    end
  end

  def action(:log_in_action, _params, component) do
    put_state(component, :result, {:logged, Logger.error("my action text")})
  end

  def action(:log_in_template, _params, component) do
    put_state(component, :log_in_template?, true)
  end

  # The template stops logging, so the handler gets no more texts from it.
  def action(:read_texts, _params, component) do
    put_state(component, log_in_template?: false, result: LogHandlerFixture.await_texts())
  end

  def action(:remove_handler, _params, component) do
    put_state(component, :result, {:removed, LogHandlerFixture.remove()})
  end

  defp log_from_template do
    inspect(Logger.error("my template text"))
  end
end
