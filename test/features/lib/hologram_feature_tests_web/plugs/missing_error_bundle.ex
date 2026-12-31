defmodule HologramFeatureTestsWeb.Plugs.MissingErrorBundle do
  @moduledoc false

  # A deploy can remove the error bundle that a document loaded before it names. The bundle is there
  # for the whole test run, so while the cookie is set, a request for it is turned into one for a
  # bundle that doesn't exist, which the router answers as it does any other.
  #
  # Scoped by cookie, so concurrently running test files are unaffected, and idle unless a test
  # sets it.

  import Plug.Conn

  @cookie "hologram_missing_error_bundle"

  @missing_bundle "runtime-errors-MISSING0.js"

  @doc """
  Returns the name of the cookie that makes the error bundle missing.
  """
  @spec cookie() :: String.t()
  def cookie, do: @cookie

  @spec init(keyword) :: keyword
  def init(opts), do: opts

  @spec call(Plug.Conn.t(), keyword) :: Plug.Conn.t()
  def call(%Plug.Conn{path_info: ["hologram", "runtime-errors-" <> _rest]} = conn, _opts) do
    conn = fetch_cookies(conn)

    if conn.cookies[@cookie] do
      %{
        conn
        | path_info: ["hologram", @missing_bundle],
          request_path: "/hologram/#{@missing_bundle}"
      }
    else
      conn
    end
  end

  def call(conn, _opts), do: conn
end
