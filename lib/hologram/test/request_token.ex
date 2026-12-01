defmodule Hologram.Test.RequestToken do
  @moduledoc false

  # How a request says which test it's made for: it carries the id of the test's instance (see
  # Hologram.DB.Instance). A browser sends it in its user agent, as a marker at the end of it. Nothing
  # else knows how the token gets here.

  @marker ~r/HologramTest \(([^()\s]+)\)/

  @doc """
  Returns the token the given request carries, or nil when it carries none.
  """
  @spec get(Plug.Conn.t()) :: String.t() | nil
  def get(conn) do
    with [user_agent | _rest] <- Plug.Conn.get_req_header(conn, "user-agent"),
         [_marker, token] <- Regex.run(@marker, user_agent) do
      token
    else
      _no_marker -> nil
    end
  end
end
