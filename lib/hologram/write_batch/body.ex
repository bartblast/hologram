defmodule Hologram.WriteBatch.Body do
  @moduledoc false

  # The body of a write request, read and decoded here rather than by the host's Plug.Parsers,
  # so that how big a batch may be is Hologram's to say and the client can know it. The client sends
  # no content type, which is what makes Plug.Parsers leave the body unread whatever the host
  # configured it with.

  # How many bytes the JSON of a batch's writes may take is the app's setting (see
  # Hologram.max_write_batch_size/0), read for each request.

  # Room for the rest of the envelope (the ids, the token and the data model digest, a few KB).
  # IMPORTANT: Config.batchEnvelopeSize in assets/js/config.mjs is the hand-ported twin, pinned on
  # both tiers - always update both together.
  @envelope_size 64_000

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
  Checks that the batch limit the server reads is the one the runtime bundle was compiled with,
  which the compile records in the file at the given path (see `Mix.Tasks.Compile.Hologram`), so
  that the browser doesn't hold batches to one limit while the server holds them to another. A
  value set in `config/runtime.exs` is what makes them differ: the compile doesn't read that file.
  No record, like one from a compile of an older Hologram, skips the check.
  """
  @spec validate_compiled_limit!(String.t()) :: :ok
  def validate_compiled_limit!(record_path) do
    with {:ok, content} <- File.read(record_path),
         {compiled_size, ""} <- Integer.parse(content) do
      server_size = Hologram.max_write_batch_size()

      if compiled_size != server_size do
        raise "The browser's write batch limit was compiled as #{compiled_size} bytes, but the " <>
                "server's is #{server_size} bytes. Set max_write_batch_size under the :sync " <>
                "config in config/config.exs, not config/runtime.exs, so that both use the " <>
                "same value."
      end
    end

    :ok
  end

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
    max_body_size = Hologram.max_write_batch_size() + @envelope_size

    case collect(conn, [], 0, max_body_size) do
      {:ok, body, new_conn} -> decode(body, new_conn)
      {:error, reason, new_conn} -> {:error, reason, new_conn}
    end
  end

  # A piece can come back bigger than asked for, so only the total is judged.
  defp collect(conn, pieces, size, max_body_size) do
    case Plug.Conn.read_body(conn, @read_opts) do
      {:ok, piece, new_conn} when size + byte_size(piece) > max_body_size ->
        {:error, :too_large, new_conn}

      {:ok, piece, new_conn} ->
        {:ok, IO.iodata_to_binary([pieces, piece]), new_conn}

      {:more, piece, new_conn} when size + byte_size(piece) > max_body_size ->
        {:error, :too_large, discard(new_conn, size + byte_size(piece), max_body_size)}

      {:more, piece, new_conn} when byte_size(piece) < @min_piece_size ->
        {:error, :timeout, new_conn}

      {:more, piece, new_conn} ->
        collect(new_conn, [pieces, piece], size + byte_size(piece), max_body_size)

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

  defp discard(conn, size, max_body_size) when size > max_body_size + @max_discarded_size,
    do: conn

  defp discard(conn, size, max_body_size) do
    case Plug.Conn.read_body(conn, @read_opts) do
      {:more, piece, new_conn} when byte_size(piece) >= @min_piece_size ->
        discard(new_conn, size + byte_size(piece), max_body_size)

      {:error, _reason} ->
        conn

      {_tag, _piece, new_conn} ->
        new_conn
    end
  end
end
