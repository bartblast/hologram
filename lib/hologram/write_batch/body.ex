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

  # How many bytes of memory decoding may take for each byte of the batch limit, when that's more than
  # any client request may take. With the default batch limit both are the same, so only an app that
  # raised it lets a batch take more. Ordinary writes take 10 to 16 bytes for each byte of JSON, so a
  # batch near the limit can be refused. Creates of entities with hundreds of integer attributes with
  # names of one or two letters take up to 33, and a long string of characters that JSON escapes, like
  # line breaks, takes even more.
  @memory_per_byte 16

  @doc """
  Decodes the body of a write request as a JSON object.

  Returns `:invalid` for a body that isn't one, and `:memory_limit` for one that takes more memory to
  decode than `max_memory/0`.
  """
  @spec decode(binary) :: {:ok, map} | {:error, :invalid | :memory_limit}
  def decode(body) when byte_size(body) < @max_inline_size, do: decode_object(body)

  def decode(body) do
    case CappedProcess.run(fn -> decode_object(body) end, max_memory()) do
      {:ok, result} -> result
      {:error, :memory_limit} -> {:error, :memory_limit}
    end
  end

  @doc """
  Returns how many bytes a write request may take on top of the JSON of its batch's writes.
  """
  @spec envelope_size() :: pos_integer
  def envelope_size, do: @envelope_size

  @doc """
  Returns how many bytes of memory decoding the body of a write request may take.
  """
  @spec max_memory() :: pos_integer
  def max_memory do
    max(CappedProcess.max_decode_memory(), @memory_per_byte * Hologram.max_write_batch_size())
  end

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
end
