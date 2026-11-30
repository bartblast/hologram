defmodule Hologram.Sync.Request do
  @moduledoc false

  # What a browser asks of its sync session (see `Hologram.Sync.Session`), as the body of a POST
  # carries it: the JSON spelling of the session's ops, since the session takes them as they come
  # and must be handed none it doesn't know.
  #
  # A request can wait long for its session to run it, so it waits encoded, as one binary, with each
  # subscribe's arguments encoded inside it. Decoded, a value can take hundreds of times the memory
  # its encoding does, and nothing tells how much: a regex is compiled, and a list of empty strings
  # is many small terms.

  alias Hologram.Runtime.Deserializer

  # The browser's own requests stay far below it: a page of the rows it holds is the biggest.
  @max_size 1_000_000

  # A session's own token is far shorter (see `Hologram.Sync.Session`).
  @max_token_size 64

  # What a request takes beside its encoded ops while it waits, however few they are.
  @overhead 250

  @type op :: {:release, String.t()} | {:subscribe, String.t(), String.t(), String.t(), binary}

  @doc """
  Returns the ops of the given encoded request (see `encode/1`), in order. The arguments of a
  subscribe are still encoded (see `decode_args/1`).

  The ops share no memory with the request.
  """
  @spec decode(binary) :: list(op)
  # sobelow_skip ["Misc.BinToTerm"]
  def decode(request), do: :erlang.binary_to_term(request, [:safe])

  @doc """
  Returns the given encoded arguments of a subscribe, or nil for ones this build can't read, like
  ones naming an atom it doesn't have, or that aren't a list.
  """
  @spec decode_args(binary) :: list(any) | nil
  def decode_args(encoded_args) do
    encoded_args
    |> :erlang.binary_to_term([:safe])
    |> read_args()
  rescue
    # The spelling is the browser's, and what it can be wrong in is as varied as what a term can be.
    _error -> nil
  end

  @doc """
  Returns the encoded request for the ops spelled by the given list, or `:error` when any of them is
  one the session doesn't know:

    * `["release", key]`

    * `["subscribe", key, module, field, args]`, with the arguments in the format a command's
      params travel in (see `Hologram.Runtime.Deserializer.deserialize/1`). They are not looked
      into: ones this build can't read are the session's to refuse, since the other ops are still to
      be run.

  The request shares no memory with the spellings. A string parsed out of a body can be a slice of
  it, and would keep all of it for as long as the request waits.
  """
  @spec encode(any) :: {:ok, binary} | :error
  def encode(spellings) when is_list(spellings) do
    ops = Enum.map(spellings, &parse_op/1)

    if :error in ops, do: :error, else: {:ok, :erlang.term_to_binary(ops)}
  end

  def encode(_spellings), do: :error

  @doc """
  Returns the given token of a session, sharing no memory with the body it was parsed from, or
  `:error` when it can't be one.
  """
  @spec parse_token(any) :: {:ok, String.t()} | :error
  def parse_token(token) when is_binary(token) and byte_size(token) <= @max_token_size do
    {:ok, :binary.copy(token)}
  end

  def parse_token(_token), do: :error

  @doc """
  Returns the number of bytes the given encoded request counts for while it waits to be run.
  """
  @spec size(binary) :: pos_integer
  def size(request), do: byte_size(request) + @overhead

  @doc """
  Returns true if the given parsed body is bigger than a request may be, in bytes of Erlang's
  external format.

  Measured on the parsed body rather than by a content-length, which a request sent in chunks
  doesn't have.
  """
  @spec too_big?(any) :: boolean
  def too_big?(body_params), do: :erlang.external_size(body_params) > @max_size

  defp parse_op(["release", key]) when is_binary(key), do: {:release, key}

  defp parse_op(["subscribe", key, module, field, args])
       when is_binary(key) and is_binary(module) and is_binary(field) do
    {:subscribe, key, module, field, :erlang.term_to_binary(args)}
  end

  defp parse_op(_spelling), do: :error

  defp read_args([_version, _data] = spelling) do
    case Deserializer.deserialize(spelling) do
      args when is_list(args) -> args
      _not_a_list -> nil
    end
  end

  defp read_args(_spelling), do: nil
end
