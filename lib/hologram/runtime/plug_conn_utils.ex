defmodule Hologram.Runtime.PlugConnUtils do
  @moduledoc false

  # TODO: consider moving to Hologram.Transport (transport/adapter layer) when splitting up Hologram.Runtime

  require Logger

  alias Hologram.Runtime.Cookie

  @doc """
  Extracts cookies from the Plug.Conn struct.

  Each cookie value is decoded using Cookie.decode/1,
  which handles both Hologram-encoded cookies (with "%H" prefix) and plain
  string cookies.

  The "hologram_replica" and "hologram_session" cookies are automatically excluded
  from the cookies map.

  A cookie that can't be decoded, or holds a value Cookie.decode/1 refuses, is left out of the
  cookies map and a warning naming the cookie is logged, never its value, since it can hold a
  secret. The browser can forge any cookie, so a raise here would fail every request of that
  browser before any app code runs. The other cookies are kept.

  ## Parameters

    * `conn` - A Plug connection struct
  """
  @spec extract_cookies(Plug.Conn.t()) :: %{String.t() => any}
  def extract_cookies(conn) do
    conn
    |> Map.fetch!(:cookies)
    |> Map.drop(["hologram_replica", "hologram_session"])
    |> Enum.reduce(%{}, fn {key, value}, acc ->
      case decode_cookie(key, value) do
        {:ok, decoded} -> Map.put(acc, key, decoded)
        :error -> acc
      end
    end)
  end

  @doc """
  Initializes the given Plug.Conn by fetching cookies and session data.
  This ensures that both cookies and session are available for subsequent operations on the connection.
  """
  @spec init_conn(Plug.Conn.t()) :: Plug.Conn.t()
  def init_conn(conn) do
    conn
    |> Plug.Conn.fetch_cookies()
    |> Plug.Conn.fetch_session()
  end

  defp decode_cookie(key, value) do
    {:ok, Cookie.decode(value)}
  rescue
    error ->
      Logger.warning(
        "cookie #{inspect(key)} was left out, since it can't be decoded: #{Exception.message(error)}"
      )

      :error
  end
end
