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

  alias Hologram.Auth
  alias Hologram.Runtime.Deserializer

  # The bits a number takes in front of a request's ops, and the ones the count of the numbers it
  # replaces does.
  @number_bits 64
  @count_bits 8

  # The highest number a request can have.
  @max_number Bitwise.bsl(1, @number_bits) - 1

  # The most requests one can replace. A browser names no more, see MAX_REPLACED in LazyQueries.
  @max_replaced 100

  # The browser's own requests stay far below it: a page of the rows it holds is the biggest.
  @max_size 1_000_000

  # The most bytes the JSON of a request may take. The browser's spelling, which has no whitespace,
  # takes at most 6 characters a byte of @max_size, which is what a control character in a string
  # takes, so every request within that fits.
  @max_body_size 8_000_000

  # The digits of the highest number a row can carry, which Postgres stores in 64 bits.
  @max_seq_digits 19

  # A session's own token is far shorter (see `Hologram.Sync.Session`).
  @max_token_size 64

  # What a request takes beside its encoded ops while it waits, however few they are.
  @overhead 250

  @type op ::
          {:hold, list({String.t(), list({String.t(), non_neg_integer | nil})})}
          | {:release, String.t()}
          | {:subscribe, String.t(), String.t(), String.t(), binary}

  @doc """
  Returns the ops of the given encoded request (see `encode/3`), in order. The arguments of a
  subscribe are still encoded (see `decode_args/1`).

  The ops share no memory with the request.
  """
  @spec decode(binary) :: list(op)
  # sobelow_skip ["Misc.BinToTerm"]
  def decode(request) do
    {_number, _replaced, ops} = split(request)

    :erlang.binary_to_term(ops, [:safe])
  end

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
  Returns the encoded request with the given number (see `number/1`), replacing the requests with the
  given numbers (see `replaced/1`), for the ops spelled by the given list, or `:error` when a number
  can't be one, there are too many of them, or any of the ops is one the session doesn't know:

    * `["hold", rows_by_label]` - rows of lazy types, per entity type label, each as `[id, seq]`:
      the number the client holds of the row as a string of its digits, or nil

    * `["release", key]`

    * `["subscribe", key, module, field, args]`, with the arguments in the format a command's
      params travel in (see `Hologram.Runtime.Deserializer.deserialize/1`). They are not looked
      into: ones this build can't read are the session's to refuse, since the other ops are still to
      be run.

  The request shares no memory with the spellings. A string parsed out of a body can be a slice of
  it, and would keep all of it for as long as the request waits.
  """
  @spec encode(any, any, any) :: {:ok, binary} | :error
  def encode(number, replaced, spellings) when is_list(replaced) and is_list(spellings) do
    ops = Enum.map(spellings, &parse_op/1)

    if Enum.all?([number | replaced], &number?/1) and length(replaced) <= @max_replaced and
         :error not in ops do
      numbers = for replaced_number <- replaced, into: <<>>, do: pack_number(replaced_number)

      {:ok,
       <<pack_number(number)::binary, length(replaced)::size(@count_bits), numbers::binary,
         :erlang.term_to_binary(ops, minor_version: 2)::binary>>}
    else
      :error
    end
  end

  def encode(_number, _replaced, _spellings), do: :error

  @doc """
  Returns how many bytes the body of a request may take.
  """
  @spec max_body_size() :: pos_integer
  def max_body_size, do: @max_body_size

  @doc """
  Returns the number of the given encoded request, which no other request a client makes of one
  session has.
  """
  @spec number(binary) :: non_neg_integer
  def number(request) do
    {number, _replaced, _ops} = split(request)

    number
  end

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
  Returns the numbers of the requests the given encoded one was made in place of: the client gave up
  on them, having got no answer, or one saying they couldn't be taken, and they can reach the session
  yet.
  """
  @spec replaced(binary) :: list(non_neg_integer)
  def replaced(request) do
    {_number, replaced, _ops} = split(request)

    for <<number::size(@number_bits) <- replaced>>, do: number
  end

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

  defp number?(term), do: is_integer(term) and term in 0..@max_number

  defp pack_number(number), do: <<number::size(@number_bits)>>

  # The rows a browser holds of the type with the given label.
  defp parse_held({label, rows}) when is_list(rows) do
    parsed = Enum.map(rows, &parse_held_row/1)

    if :error in parsed, do: :error, else: {label, parsed}
  end

  defp parse_held(_spelling), do: :error

  # Only an id this app generates packs into the bytes a session keeps it as (see
  # `Hologram.Sync.PackedIds`).
  defp parse_held_row([id, spelled_seq]) do
    with id when id != nil <- Auth.canonical_id(id),
         {:ok, seq} <- parse_seq(spelled_seq) do
      {id, seq}
    else
      _not_a_row -> :error
    end
  end

  defp parse_held_row(_spelling), do: :error

  defp parse_op(["hold", rows_by_label]) when is_map(rows_by_label) do
    held = Enum.map(rows_by_label, &parse_held/1)

    if :error in held, do: :error, else: {:hold, held}
  end

  defp parse_op(["release", key]) when is_binary(key), do: {:release, key}

  defp parse_op(["subscribe", key, module, field, args])
       when is_binary(key) and is_binary(module) and is_binary(field) do
    {:subscribe, key, module, field, :erlang.term_to_binary(args, minor_version: 2)}
  end

  defp parse_op(_spelling), do: :error

  # A number past 2^53 doesn't fit a JavaScript number, so every one is spelled as its digits.
  defp parse_seq(nil), do: {:ok, nil}

  defp parse_seq(spelling) when is_binary(spelling) and byte_size(spelling) <= @max_seq_digits do
    if spelling =~ ~r/\A[0-9]+\z/, do: {:ok, String.to_integer(spelling)}, else: :error
  end

  defp parse_seq(_spelling), do: :error

  defp read_args([_version, _data] = spelling) do
    case Deserializer.deserialize(spelling) do
      args when is_list(args) -> args
      _not_a_list -> nil
    end
  end

  defp read_args(_spelling), do: nil

  # The number of the given encoded request, the packed numbers it replaces, and its encoded ops.
  defp split(
         <<number::size(@number_bits), count::size(@count_bits),
           replaced::binary-size(count * div(@number_bits, 8)), ops::binary>>
       ) do
    {number, replaced, ops}
  end
end
