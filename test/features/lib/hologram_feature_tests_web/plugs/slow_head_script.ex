defmodule HologramFeatureTestsWeb.Plugs.SlowHeadScript do
  @moduledoc false

  # Serves an empty script for a layout to load in its head, above the Hologram runtime. The browser
  # stops at such a script until it arrives, so delaying it holds back everything below it, the
  # runtime's inline script included.
  #
  # The delay is scoped by cookie, so concurrently running test files are unaffected, and the script
  # is served at once unless a test sets it.

  import Plug.Conn

  @cookie "hologram_head_script_delay_ms"

  @path "/slow-head-script.js"

  @doc """
  Returns the name of the cookie carrying the delay, in milliseconds.
  """
  @spec cookie() :: String.t()
  def cookie, do: @cookie

  @doc """
  Returns the path the script is served under.
  """
  @spec path() :: String.t()
  def path, do: @path

  @spec init(keyword) :: keyword
  def init(opts), do: opts

  @spec call(Plug.Conn.t(), keyword) :: Plug.Conn.t()
  def call(%Plug.Conn{request_path: @path} = conn, _opts) do
    conn = fetch_cookies(conn)

    with delay_ms when is_binary(delay_ms) <- conn.cookies[@cookie],
         {delay_ms, ""} <- Integer.parse(delay_ms) do
      Process.sleep(delay_ms)
    end

    # Not kept in the browser's HTTP cache, so every load of a page asks for it.
    conn
    |> put_resp_content_type("text/javascript")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(200, "")
    |> halt()
  end

  def call(conn, _opts), do: conn
end
