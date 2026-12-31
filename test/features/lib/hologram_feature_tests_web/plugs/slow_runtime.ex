defmodule HologramFeatureTestsWeb.Plugs.SlowRuntime do
  @moduledoc false

  # A tab reads the local store once its runtime has loaded, after the server rendered its page.
  # Over a local loop the runtime arrives in milliseconds, so the stretch in which a page is
  # rendered but its runtime hasn't read the store yet is too short for a test to act inside. This
  # widens it on demand.
  #
  # The runtime's name carries the hash of its content, so a browser keeps it for good once it has
  # it, and a second tab would not ask the server for it at all. While the cookie is set it is sent
  # as not to be kept, so every tab of the browser asks for it again.
  #
  # Scoped by cookie, so concurrently running test files are unaffected, and idle unless a test
  # sets it.

  import Plug.Conn

  @cookie "hologram_runtime_delay_ms"

  @doc """
  Returns the name of the cookie carrying the delay, in milliseconds.
  """
  @spec cookie() :: String.t()
  def cookie, do: @cookie

  @spec init(keyword) :: keyword
  def init(opts), do: opts

  @spec call(Plug.Conn.t(), keyword) :: Plug.Conn.t()
  # The error bundle's name starts like the runtime's, but a page doesn't wait for it.
  def call(%Plug.Conn{request_path: "/hologram/runtime-errors-" <> _rest} = conn, _opts), do: conn

  def call(%Plug.Conn{request_path: "/hologram/runtime-" <> _rest} = conn, _opts) do
    conn = fetch_cookies(conn)

    case conn.cookies[@cookie] do
      delay_ms when is_binary(delay_ms) ->
        with {delay_ms, ""} <- Integer.parse(delay_ms) do
          Process.sleep(delay_ms)
        end

        register_before_send(conn, &put_resp_header(&1, "cache-control", "no-store"))

      nil ->
        conn
    end
  end

  def call(conn, _opts), do: conn
end
