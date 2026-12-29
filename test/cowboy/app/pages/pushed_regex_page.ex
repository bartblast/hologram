defmodule HologramCowboyTests.PushedRegexPage do
  use Hologram.Page

  route "/pushed-regex"

  layout HologramCowboyTests.Components.DefaultLayout

  state :result, :string

  @channel :pushed_regex

  def init(_params, component, server) do
    {
      put_state(component, :result, "none"),
      put_subscription(server, @channel)
    }
  end

  def template do
    ~HOLO"""
    <p>Result: <strong id="result">{@result}</strong></p>
    <button id="send" $click={command: :send}>Send</button>
    <button id="send_property" $click={command: :send_property}>Send property</button>
    <button id="broadcast" $click={command: :broadcast}>Broadcast</button>
    """
  end

  def action(:run, params, component) do
    [_match, number] = Regex.run(params.regex, "go to room 42")

    put_state(component, :result, "found #{number}")
  end

  # The page's only regexes are made in its commands, on the server, so its client code makes none.
  def command(:broadcast, _params, server) do
    put_broadcast(server, @channel, :run, regex: ~r/room (\d+)/)
  end

  def command(:send, _params, server) do
    put_action(server, :run, regex: ~r/room (\d+)/)
  end

  # Made from a string, so the property isn't among the ones of the app's fixed regexes. No browser
  # knows bidi classes.
  def command(:send_property, _params, server) do
    regex = Regex.compile!("room (\\p{bc=EN}+)", [:unicode])

    put_action(server, :run, regex: regex)
  end
end
