defmodule Hologram.WriteBatch.Body do
  @moduledoc false

  # The body of a write request, read (see Hologram.Runtime.RequestBody) and decoded here rather than
  # by the host's Plug.Parsers, so that how big a batch may be is Hologram's to say and the client can
  # know it.

  alias Hologram.Runtime.CappedProcess
  alias Hologram.Runtime.RequestBody

  # How many bytes the JSON of a batch's writes may take is the app's setting (see
  # Hologram.max_write_batch_size/0), read for each request.

  # Room for the rest of the envelope (the ids, the token and the data model digest, a few KB).
  # IMPORTANT: Config.batchEnvelopeSize in assets/js/config.mjs is the hand-ported twin, pinned on
  # both tiers - always update both together.
  @envelope_size 64_000

  # A body smaller than this is decoded in the calling process, since even the densest JSON of its
  # size takes only a few MB.
  @max_inline_size 100_000

  # How many bytes of memory decoding may take for each byte of the batch limit. A batch the browser
  # can make must always fit, since a refused one loses the user's writes. The densest ones, creates of
  # entities with hundreds of integer attributes with names of one or two letters, take up to 33, and
  # creates of a few fields up to 17. JSON made to take the most memory, like a list of empty maps,
  # takes 45 to 70.
  @memory_per_byte 40

  # What decoding may take at the least, however low the app set the batch limit.
  @min_memory_limit 64_000_000

  @doc """
  Decodes the body of a write request as a JSON object.

  Returns `:invalid` for a body that isn't one, and `:too_large` for one that takes more memory to
  decode than a batch within the limit can need.
  """
  @spec decode(binary) :: {:ok, map} | {:error, :too_large | :invalid}
  def decode(body) when byte_size(body) < @max_inline_size, do: decode_object(body)

  def decode(body) do
    case CappedProcess.run(fn -> decode_object(body) end, memory_limit()) do
      {:ok, result} -> result
      {:error, :memory_limit} -> {:error, :too_large}
    end
  end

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
  Reads the request's body, without decoding it (see `decode/1`).

  Returns `:too_large` for a body over the limit and `:timeout` for one that stopped arriving, each
  with the conn to answer on. See `Hologram.Runtime.RequestBody.read/2` for what else a web server can
  do with a body that stopped arriving.
  """
  @spec read(Plug.Conn.t()) ::
          {:ok, binary, Plug.Conn.t()} | {:error, :too_large | :timeout, Plug.Conn.t()}
  def read(conn), do: RequestBody.read(conn, Hologram.max_write_batch_size() + @envelope_size)

  defp decode_object(body) do
    case Jason.decode(body) do
      {:ok, payload} when is_map(payload) -> {:ok, payload}
      _fallback -> {:error, :invalid}
    end
  end

  defp memory_limit do
    max(@min_memory_limit, @memory_per_byte * Hologram.max_write_batch_size())
  end
end
