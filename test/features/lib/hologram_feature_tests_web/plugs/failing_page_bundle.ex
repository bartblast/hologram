defmodule HologramFeatureTestsWeb.Plugs.FailingPageBundle do
  @moduledoc false

  # A page whose bundle can't be fetched stays without its code until a later fetch brings it. This
  # answers the browser's next page bundle requests with an error, as many of them as the cookie
  # says, and counts the cookie down with each.
  #
  # A bundle's name carries the hash of its content, so a browser keeps it for good once it has it,
  # and would not ask the server for it again. While the cookie is set, also at 0, a bundle is sent
  # as not to be kept.
  #
  # Scoped by cookie, so concurrently running test files are unaffected, and idle unless a test
  # sets it.

  import Plug.Conn

  @cookie "hologram_page_bundle_failures"

  @doc """
  Returns the name of the cookie carrying the number of requests still to fail.
  """
  @spec cookie() :: String.t()
  def cookie, do: @cookie

  @spec init(keyword) :: keyword
  def init(opts), do: opts

  @spec call(Plug.Conn.t(), keyword) :: Plug.Conn.t()
  def call(%Plug.Conn{request_path: "/hologram/page-" <> _rest} = conn, _opts) do
    conn = fetch_cookies(conn)

    with count when is_binary(count) <- conn.cookies[@cookie],
         {count, ""} <- Integer.parse(count) do
      conn
      |> register_before_send(&put_resp_header(&1, "cache-control", "no-store"))
      |> maybe_fail(count)
    else
      _no_count -> conn
    end
  end

  def call(conn, _opts), do: conn

  defp maybe_fail(conn, count) when count > 0 do
    conn
    |> put_resp_cookie(@cookie, to_string(count - 1), http_only: false)
    |> send_resp(503, "")
    |> halt()
  end

  defp maybe_fail(conn, _count), do: conn
end
