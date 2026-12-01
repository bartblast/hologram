defmodule HologramFeatureTests.ErrorPages.ErrorPage1 do
  use Hologram.ErrorPage

  alias Hologram.UI.Link
  alias HologramFeatureTests.ErrorPages.Page1
  alias HologramFeatureTests.ErrorPages.Page3

  status [401, :forbidden]

  layout HologramFeatureTests.Components.DefaultLayout

  state :init_status, :integer
  state :result, :string

  # The status is copied into state so that an action can report the one its page was mounted with.
  def init(params, component, _server) do
    put_state(component, init_status: params.status, result: "none")
  end

  def template do
    ~HOLO"""
    <h1>Error Pages / Error Page 1</h1>

    <p>
      <button $click="put_result">Run action</button>
      <button $click={command: :put_result}>Run command</button>
      <button $click={command: :allow_page_7}>Allow page 7</button>
      <button $click={command: :deny_page_7}>Deny page 7 with 401</button>
    </p>

    <p>
      <Link to={Page1}>Origin link</Link>
      <Link to={Page3}>Unauthorized link</Link>
      <a href="/external">External link</a>
    </p>

    <p>
      Status: <strong id="status">{@status}</strong>
    </p>
    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:put_command_result, _params, component) do
    put_state(component, :result, "command ran on #{component.state.init_status}")
  end

  def action(:put_denial_result, params, component) do
    put_state(component, :result, params.result)
  end

  def action(:put_result, _params, component) do
    put_state(component, :result, "action ran on #{component.state.init_status}")
  end

  def command(:allow_page_7, _params, server) do
    server
    |> delete_session(:error_pages_denial_status)
    |> put_action(:put_denial_result, result: "page 7 allowed")
  end

  def command(:deny_page_7, _params, server) do
    server
    |> put_session(:error_pages_denial_status, :unauthorized)
    |> put_action(:put_denial_result, result: "page 7 denied with 401")
  end

  def command(:put_result, _params, server) do
    put_action(server, :put_command_result)
  end
end
