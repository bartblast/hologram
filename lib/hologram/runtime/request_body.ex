defmodule Hologram.Runtime.RequestBody do
  @moduledoc false

  # Reads the body of a request here rather than in the host's Plug.Parsers, so that how big it may be
  # is Hologram's to say. The client sends no content type with such a request, which is what makes
  # Plug.Parsers leave the body unread whatever the host configured it with.

  # How much more than the limit is read and thrown away, so that the client gets the refusal rather
  # than a connection reset under its upload, which it would take for being offline.
  @max_discarded_size 64_000_000

  # Small, so that the read timeout, which the web server gives to each piece, cuts off only a
  # connection that has all but stopped and not a slow one.
  @read_opts [length: 16_000, read_length: 16_000, read_timeout: 15_000]

  # The web server hands over a piece this short with more to come only when it timed out waiting
  # for the rest of the piece (Bandit over HTTP/2 does, where others raise or keep waiting).
  @min_piece_size 1_000

  @doc """
  Reads the request's body, which may take at most the given number of bytes.

  Returns `:too_large` for a body over the limit and `:timeout` for one that stopped arriving, each
  with the conn to answer on. For a body that stopped arriving, a web server can also raise (Bandit
  does over HTTP/1), close the connection (Cowboy does over HTTP/1) or keep waiting while the
  connection carries other data (Cowboy does over HTTP/2).
  """
  @spec read(Plug.Conn.t(), pos_integer) ::
          {:ok, binary, Plug.Conn.t()} | {:error, :too_large | :timeout, Plug.Conn.t()}
  def read(conn, max_size), do: collect(conn, [], 0, max_size)

  # A piece can come back bigger than asked for, so only the total is judged.
  defp collect(conn, pieces, size, max_size) do
    case Plug.Conn.read_body(conn, @read_opts) do
      {:ok, piece, new_conn} when size + byte_size(piece) > max_size ->
        {:error, :too_large, new_conn}

      {:ok, piece, new_conn} ->
        {:ok, IO.iodata_to_binary([pieces, piece]), new_conn}

      {:more, piece, new_conn} when size + byte_size(piece) > max_size ->
        {:error, :too_large, discard(new_conn, size + byte_size(piece), max_size)}

      {:more, piece, new_conn} when byte_size(piece) < @min_piece_size ->
        {:error, :timeout, new_conn}

      {:more, piece, new_conn} ->
        collect(new_conn, [pieces, piece], size + byte_size(piece), max_size)

      {:error, _reason} ->
        {:error, :timeout, conn}
    end
  end

  defp discard(conn, size, max_size) when size > max_size + @max_discarded_size,
    do: conn

  defp discard(conn, size, max_size) do
    case Plug.Conn.read_body(conn, @read_opts) do
      {:more, piece, new_conn} when byte_size(piece) >= @min_piece_size ->
        discard(new_conn, size + byte_size(piece), max_size)

      {:error, _reason} ->
        conn

      {_tag, _piece, new_conn} ->
        new_conn
    end
  end
end
