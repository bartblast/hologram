defmodule Hologram.WriteBatch.Body do
  @moduledoc false

  # The body of a write request, read (see Hologram.Runtime.RequestBody) and decoded here rather than
  # by the host's Plug.Parsers, so that how big a batch may be is Hologram's to say and the client can
  # know it.

  alias Hologram.Runtime.RequestBody

  # How many bytes the JSON of a batch's writes may take is the app's setting (see
  # Hologram.max_write_batch_size/0), read for each request.

  # Room for the rest of the envelope (the ids, the token and the data model digest, a few KB).
  # IMPORTANT: Config.batchEnvelopeSize in assets/js/config.mjs is the hand-ported twin, pinned on
  # both tiers - always update both together.
  @envelope_size 64_000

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
  `:invalid` for one that isn't a JSON object, each with the conn to answer on. See
  `Hologram.Runtime.RequestBody.read/2` for what else a web server can do with a body that stopped
  arriving.
  """
  @spec read(Plug.Conn.t()) ::
          {:ok, map, Plug.Conn.t()} | {:error, :too_large | :timeout | :invalid, Plug.Conn.t()}
  def read(conn) do
    max_body_size = Hologram.max_write_batch_size() + @envelope_size

    case RequestBody.read(conn, max_body_size) do
      {:ok, body, new_conn} -> decode(body, new_conn)
      {:error, reason, new_conn} -> {:error, reason, new_conn}
    end
  end

  defp decode(body, conn) do
    case Jason.decode(body) do
      {:ok, payload} when is_map(payload) -> {:ok, payload, conn}
      _fallback -> {:error, :invalid, conn}
    end
  end
end
