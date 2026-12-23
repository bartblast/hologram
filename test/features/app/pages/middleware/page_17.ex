defmodule HologramFeatureTests.Middleware.Page17 do
  use Hologram.Page

  alias HologramFeatureTests.Middleware.Component2
  alias HologramFeatureTests.Middleware.Page13
  alias HologramFeatureTests.Middleware.Page18

  route "/middleware/17"

  layout HologramFeatureTests.Components.DefaultLayout

  # Ends the page's commands the way their outcome param says. The page's own request has no such
  # param, so it goes through.
  middleware :end_command

  state :result, :string, default: "command origin"

  def end_command(server, _opts) do
    case server.params[:outcome] do
      :redirect_to_page ->
        put_redirect(server, Page18)

      :redirect_to_page_with_params ->
        put_redirect(server, Page13, a: 5, b: "command_redirect")

      :redirect_to_non_page ->
        put_redirect(server, "/hologram/ping")

      # The tests open this page on localhost, so the same server's IP address is another origin.
      :redirect_to_other_origin ->
        put_redirect(server, "#{server.scheme}://127.0.0.1:#{server.port}/hologram/ping")

      :no_content ->
        put_status(server, 204)

      :forbidden ->
        put_status(server, 403)

      _fallback ->
        server
    end
  end

  # The inline script counts its own runs, which is how the tests tell a client-side navigation
  # from a document load: a load runs it again and resets the count.
  def template do
    ~HOLO"""
    <h1>Middleware / Page 17</h1>

    <button id="redirect_to_page" $click={command: :run, params: %{outcome: :redirect_to_page}}>redirect to page</button>
    <button id="redirect_to_page_with_params" $click={command: :run, params: %{outcome: :redirect_to_page_with_params}}>redirect to page with params</button>
    <button id="redirect_to_non_page" $click={command: :run, params: %{outcome: :redirect_to_non_page}}>redirect to non-page</button>
    <button id="redirect_to_other_origin" $click={command: :run, params: %{outcome: :redirect_to_other_origin}}>redirect to other origin</button>
    <button id="no_content" $click={command: :run, params: %{outcome: :no_content}}>no content</button>
    <button id="forbidden" $click={command: :run, params: %{outcome: :forbidden}}>forbidden</button>
    <button id="pass" $click={command: :run, params: %{outcome: :pass}}>pass</button>

    <p id="result">{@result}</p>

    <Component2 cid="component_2" />

    <script>
      {%raw}
        window.__documentLoads = (window.__documentLoads || 0) + 1;
      {/raw}
    </script>
    """
  end

  def action(:show_result, params, component) do
    put_state(component, :result, params.value)
  end

  def command(:run, _params, server) do
    put_action(server, :show_result, value: "command ran")
  end
end
