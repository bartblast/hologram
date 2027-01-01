defmodule HologramFeatureTests.LoggerPage do
  use Hologram.Page

  route "/logger"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :any

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="log_raising_callback"> Log raising callback </button>
      <button $click="log_raising_fun"> Log raising fun </button>
      <button $click="log_waiting_fun"> Log waiting fun </button>
    </p>
    <p>
      Result: <strong id="result"><code>{inspect(@result)}</code></strong>
    </p>
    """
  end

  def action(:log_raising_callback, _params, component) do
    callback = fn _report -> raise "my callback error" end
    result = :logger.error(%{my_key: "my value"}, %{report_cb: callback})

    put_state(component, :result, result)
  end

  # Logger runs a message function before it calls the Erlang logger, so an error raised in one fails the
  # action. The Erlang logger logs it instead.
  def action(:log_raising_fun, _params, component) do
    result = :logger.error(fn _arg -> raise "my fun error" end, :my_arg)

    put_state(component, :result, result)
  end

  # The process runs only once the function waits.
  def action(:log_waiting_fun, _params, component) do
    action_pid = self()
    spawn_link(fn -> send(action_pid, {:text, "my text"}) end)

    result =
      :logger.error(
        fn prefix ->
          receive do
            {:text, text} -> {~c"~ts: ~p", [prefix, text]}
          end
        end,
        "my prefix"
      )

    put_state(component, :result, result)
  end
end
