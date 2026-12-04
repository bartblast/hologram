defmodule HologramFeatureTests.ErrorPages.Page7 do
  use Hologram.Page

  route "/error-pages/7"

  layout HologramFeatureTests.Components.DefaultLayout

  middleware :maybe_deny

  state :result, :string, default: "none"

  # The session tells whether the page is denied, so that it can change while the identity, which
  # decides on its own whether a history entry is restored, stays the same.
  def maybe_deny(server, _opts) do
    case get_session(server, :error_pages_denial_status) do
      nil -> server
      status -> put_status(server, status)
    end
  end

  def template do
    ~HOLO"""
    <h1>Error Pages / Page 7</h1>

    <p>
      <button $click={command: :deny}>Deny</button>
    </p>

    <p>
      <a href="/external">External link</a>
    </p>

    <p>
      Result: <strong id="result">{@result}</strong>
    </p>
    """
  end

  def action(:put_result, params, component) do
    put_state(component, :result, params.result)
  end

  def command(:deny, _params, server) do
    server
    |> put_session(:error_pages_denial_status, :forbidden)
    |> put_action(:put_result, result: "denied with 403")
  end
end
