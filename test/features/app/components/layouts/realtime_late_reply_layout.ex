defmodule HologramFeatureTests.Components.RealtimeLateReplyLayout do
  use Hologram.Component

  alias Hologram.UI.Runtime

  @marker_channel {:room, 26}
  @late_put_channel {:room, 27}
  @late_delete_channel {:room, 28}

  state :landed, :string
  state :received_put, :string
  state :received_delete, :string

  # Shared by Realtime.Page26 and Realtime.Page27, which both declare its subscriptions. Its slow
  # commands are clicked on Page26 and their replies land after the navigation to Page27. Each one
  # also broadcasts on the marker channel, whose self echo shows that the late reply has landed.
  def init(_props, component, server) do
    {
      put_state(component, landed: "none", received_put: "none", received_delete: "none"),
      server
      |> put_subscription(@marker_channel)
      |> put_subscription(@late_delete_channel)
    }
  end

  def template do
    ~HOLO"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <Runtime />
      </head>
      <body>
        <p>Landed: <strong id="landed">{@landed}</strong></p>
        <p>Channel 27: <strong id="received-put">{@received_put}</strong></p>
        <p>Channel 28: <strong id="received-delete">{@received_delete}</strong></p>
        <button $click={command: :subscribe_slowly}>Subscribe slowly</button>
        <button $click={command: :unsubscribe_slowly}>Unsubscribe slowly</button>
        <slot />
      </body>
    </html>
    """
  end

  def action(:show_landed, params, component) do
    put_state(component, :landed, params[:message])
  end

  def action(:show_put, params, component) do
    put_state(component, :received_put, params[:message])
  end

  def action(:show_delete, params, component) do
    put_state(component, :received_delete, params[:message])
  end

  # The sleeps stand in for slow writes, so that the replies land after the navigation.
  def command(:subscribe_slowly, _params, server) do
    Process.sleep(3_000)

    server
    |> put_subscription(@late_put_channel)
    |> put_broadcast(@marker_channel, :show_landed, message: "landed")
  end

  def command(:unsubscribe_slowly, _params, server) do
    Process.sleep(3_000)

    server
    |> delete_subscription(@late_delete_channel)
    |> put_broadcast(@marker_channel, :show_landed, message: "landed")
  end
end
