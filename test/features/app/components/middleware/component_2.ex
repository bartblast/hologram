defmodule HologramFeatureTests.Middleware.Component2 do
  use Hologram.Component

  alias HologramFeatureTests.Middleware.Page3

  # Lets no command through, as a login check does for a visitor who isn't logged in.
  middleware :gate

  def gate(server, _opts) do
    put_redirect(server, Page3)
  end

  def template do
    ~HOLO"""
    <button id="run_gated_command" $click={command: :run_gated, params: %{}}>run gated command</button>
    """
  end

  def command(:run_gated, _params, server) do
    server
  end
end
