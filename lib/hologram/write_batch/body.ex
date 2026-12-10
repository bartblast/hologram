defmodule Hologram.WriteBatch.Body do
  @moduledoc false

  # The body of a write request, read and decoded here rather than by the host's Plug.Parsers,
  # so that how big a batch may be is Hologram's to say and the client can know it. The client sends
  # no content type, which is what makes Plug.Parsers leave the body unread whatever the host
  # configured it with.

  # In bytes of the JSON of a batch's writes.
  # IMPORTANT: Config.maxBatchSize in assets/js/config.mjs is the hand-ported twin, pinned on both
  # tiers - always update both together.
  @max_batch_size 8_000_000

  # Room for the rest of the envelope (the ids, the token and the data model digest, a few KB).
  # IMPORTANT: Config.batchEnvelopeSize in assets/js/config.mjs is the hand-ported twin, pinned on
  # both tiers - always update both together.
  @envelope_size 64_000

  @max_body_size @max_batch_size + @envelope_size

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
  Returns how many bytes a write request may take on top of the JSON of its batch's writes.
  """
  @spec envelope_size() :: pos_integer
  def envelope_size, do: @envelope_size

  @doc """
  Returns how many bytes the JSON of a batch's writes may take.
  """
  @spec max_batch_size() :: pos_integer
  def max_batch_size, do: @max_batch_size

  @doc """
  Reads the request's body and decodes it as a JSON object.

  Returns `:too_large` for a body over the limit, `:timeout` for one that stopped arriving, and
  `:invalid` for one that isn't a JSON object, each with the conn to answer on. For a body that stopped
  arriving, a web server can also raise (Bandit does over HTTP/1), close the connection (Cowboy does
  over HTTP/1) or keep waiting while the connection carries other data (Cowboy does over HTTP/2).
  """
  @spec read(Plug.Conn.t()) ::
          {:ok, map, Plug.Conn.t()} | {:error, :too_large | :timeout | :invalid, Plug.Conn.t()}
  def read(conn) do
    case collect(conn, [], 0) do
      {:ok, body, new_conn} -> decode(body, new_conn)
      {:error, reason, new_conn} -> {:error, reason, new_conn}
    end
  end

  # A piece can come back bigger than asked for, so only the total is judged.
  defp collect(conn, pieces, size) do
    case Plug.Conn.read_body(conn, @read_opts) do
      {:ok, piece, new_conn} when size + byte_size(piece) > @max_body_size ->
        {:error, :too_large, new_conn}

      {:ok, piece, new_conn} ->
        {:ok, IO.iodata_to_binary([pieces, piece]), new_conn}

      {:more, piece, new_conn} when size + byte_size(piece) > @max_body_size ->
        {:error, :too_large, discard(new_conn, size + byte_size(piece))}

      {:more, piece, new_conn} when byte_size(piece) < @min_piece_size ->
        {:error, :timeout, new_conn}

      {:more, piece, new_conn} ->
        collect(new_conn, [pieces, piece], size + byte_size(piece))

      {:error, _reason} ->
        {:error, :timeout, conn}
    end
  end

  defp decode(body, conn) do
    case Jason.decode(body) do
      {:ok, payload} when is_map(payload) -> {:ok, payload, conn}
      _fallback -> {:error, :invalid, conn}
    end
  end

  defp discard(conn, size) when size > @max_body_size + @max_discarded_size, do: conn

  defp discard(conn, size) do
    case Plug.Conn.read_body(conn, @read_opts) do
      {:more, piece, new_conn} when byte_size(piece) >= @min_piece_size ->
        discard(new_conn, size + byte_size(piece))

      {:error, _reason} ->
        conn

      {_tag, _piece, new_conn} ->
        new_conn
    end
  end
end
