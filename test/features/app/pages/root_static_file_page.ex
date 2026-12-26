defmodule HologramFeatureTests.RootStaticFilePage do
  use Hologram.Page

  route "/root-static-file"

  layout HologramFeatureTests.Components.DefaultLayout

  state :client_image?, :boolean, default: false

  # The first image comes with the server's render, the second one only with a client-side render.
  def template do
    ~HOLO"""
    <p>
      <img id="server_image" src={asset_path("favicon.ico")} />
    </p>
    <p>
      <button id="button" $click="show_client_image"> Show client image </button>
    </p>
    {%if @client_image?}
      <p>
        <img id="client_image" src={asset_path("favicon.ico")} />
      </p>
    {/if}
    """
  end

  def action(:show_client_image, _params, component) do
    put_state(component, :client_image?, true)
  end
end
