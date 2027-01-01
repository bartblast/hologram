defmodule Hologram.ExJsConsistency.Erlang.ZlibTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/zlib_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  defp assert_data_error(data, fun) do
    assert_error ErlangError, "Erlang error: :data_error", {:zlib, fun, [data]}
  end

  # A gzip stream with the given flags and optional fields, and a right header checksum when the flags
  # have one.
  defp gzip(flags, fields, text) do
    header = <<31, 139, 8, flags, 0::32, 0, 3, fields::binary>>

    checksum =
      if Bitwise.band(flags, 2) == 2, do: <<:erlang.crc32(header)::little-16>>, else: ""

    trailer = <<:erlang.crc32(text)::little-32, byte_size(text)::little-32>>

    header <> checksum <> :zlib.zip(text) <> trailer
  end

  defp pack(data, window_bits, level \\ :default) do
    stream = :zlib.open()
    :ok = :zlib.deflateInit(stream, level, :deflated, window_bits, 8, :default)
    packed = :zlib.deflate(stream, data, :finish)
    :ok = :zlib.close(stream)

    IO.iodata_to_binary(packed)
  end

  # Bytes that don't compress, the same ones as in the JavaScript tests.
  defp random_bytes(size) do
    {bytes, _state} =
      Enum.map_reduce(1..size, 1, fn _index, state ->
        next = Bitwise.band(state * 1_103_515_245 + 12_345, 0xFFFFFFFF)
        {Bitwise.bsr(next, 24), next}
      end)

    :binary.list_to_bin(bytes)
  end

  defp with_byte(stream, index, byte) do
    <<start::binary-size(^index), _byte, rest::binary>> = stream

    <<start::binary, byte, rest::binary>>
  end

  # Not iodata
  @invalid_terms [:abc, 1, <<1::1>>, [256], ["abc", :abc]]

  @text String.duplicate("item 1, item 4, item 9, ", 20)

  # The cases with the same expected result for all the functions that decompress, with the window
  # bits that make a stream for the function, and the size of the checksum after the blocks.
  for {fun, window_bits, checksum_size} <- [
        {:gunzip, 31, 8},
        {:uncompress, 15, 4},
        {:unzip, -15, 0}
      ] do
    describe "#{fun}/1" do
      @fun fun
      @window_bits window_bits
      @checksum_size checksum_size

      for {title, content, level} <- [
            {"empty output", "", :default},
            {"text", "Hologram", :default},
            {"output much larger than the input", {"a", 1_000_000}, :default},
            {"stored blocks", {"ab", 50_000}, 0},
            {"fixed block", "abcabcabc", :default},
            {"dynamic block", {@text, 50}, 9}
          ] do
        @content content
        @level level

        test title do
          expected =
            case @content do
              {part, count} -> String.duplicate(part, count)
              text -> text
            end

          stream = pack(expected, @window_bits, @level)

          assert apply(:zlib, @fun, [stream]) == expected
        end
      end

      test "iolist" do
        <<first, second, rest::binary>> = pack(@text, @window_bits)

        assert apply(:zlib, @fun, [[first, [second, ""] | rest]]) == @text
      end

      test "raises ErlangError if there are no bytes" do
        assert_data_error("", @fun)
        assert_data_error([], @fun)
      end

      test "raises ErlangError if the stream is truncated anywhere" do
        for level <- [0, 9] do
          stream = pack(@text, @window_bits, level)

          for size <- 1..(byte_size(stream) - 1) do
            stream
            |> binary_part(0, size)
            |> assert_data_error(@fun)
          end
        end
      end

      test "raises ErlangError if the data is damaged" do
        empty = pack("", @window_bits)
        start = binary_part(empty, 0, byte_size(empty) - 2 - @checksum_size)
        checksum = <<0::size(@checksum_size)-unit(8)>>

        for blocks <- [
              # Unknown block type
              <<7, 0, 0, 0, 0, 0>>,
              # Stored block with a wrong complement of its length
              <<1, 1, 0, 0, 0, 97>>,
              # Match that reaches before the start of the output
              <<3, 2, 0, 0, 0, 0>>
            ] do
          assert_data_error(start <> blocks <> checksum, @fun)
        end
      end
    end
  end

  # What the BEAM compresses to depends on the zlib it's linked to, so compressed bytes aren't
  # compared here, only the parts that are the same with any zlib.
  for {fun, unpack} <- [compress: :uncompress, gzip: :gunzip, zip: :unzip] do
    describe "#{fun}/1" do
      @fun fun
      @unpack unpack

      test "short text" do
        packed = apply(:zlib, @fun, ["ab"])

        assert apply(:zlib, @unpack, [packed]) == "ab"
      end

      test "empty data" do
        packed = apply(:zlib, @fun, [""])

        assert apply(:zlib, @unpack, [packed]) == ""
        assert apply(:zlib, @fun, [[]]) == packed
      end

      test "the matching function unpacks it" do
        for data <- ["", @text, random_bytes(65_669)] do
          packed = apply(:zlib, @fun, [data])

          assert is_binary(packed)
          assert apply(:zlib, @unpack, [packed]) == data
        end
      end

      test "iolist" do
        <<first, second, rest::binary>> = @text
        packed = apply(:zlib, @fun, [[first, [second, ""] | rest]])

        assert apply(:zlib, @unpack, [packed]) == @text
      end

      test "raises ArgumentError if the argument is not iodata" do
        for term <- @invalid_terms do
          assert_error ArgumentError,
                       build_argument_error_msg(1, "not an iodata term"),
                       {:zlib, @fun, [term]}
        end
      end
    end
  end

  test "compress/1, header and checksum of long data" do
    data = random_bytes(65_669)
    packed = :zlib.compress(data)
    checksum = :erlang.adler32(data)

    assert checksum > 0x7FFFFFFF
    assert <<0x78, 0x9C, _rest::binary>> = packed
    assert binary_part(packed, byte_size(packed), -4) == <<checksum::32>>
  end

  test "gzip/1, header, checksum and size of long data" do
    data = random_bytes(65_669)
    packed = :zlib.gzip(data)
    checksum = :erlang.crc32(data)

    assert checksum > 0x7FFFFFFF

    # The last byte is the operating system, which depends on the zlib.
    assert <<0x1F, 0x8B, 8, 0, 0::32, 0, _os, _rest::binary>> = packed

    assert binary_part(packed, byte_size(packed), -8) ==
             <<checksum::little-32, byte_size(data)::little-32>>
  end

  describe "gunzip/1, gzip headers, trailers and joined streams" do
    setup do
      [
        plain: gzip(0, "", "abc"),
        empty: gzip(0, "", ""),
        with_all_fields: gzip(0x1F, <<3, 0, 1, 0, 2, "name\0comment\0">>, "def")
      ]
    end

    test "joined streams", %{plain: plain} do
      assert :zlib.gunzip(plain <> gzip(0, "", "def")) == "abcdef"
    end

    test "empty streams", %{plain: plain, empty: empty} do
      assert :zlib.gunzip(empty <> plain <> empty <> empty) == "abc"
    end

    test "only empty streams", %{empty: empty} do
      assert :zlib.gunzip(empty <> empty) == ""
    end

    test "joined streams with output much larger than the input", %{plain: plain} do
      text = String.duplicate("a", 100_000)

      assert :zlib.gunzip(plain <> gzip(0, "", text) <> plain) == "abc" <> text <> "abc"
    end

    test "joined streams in an iolist", %{plain: plain, with_all_fields: with_all_fields} do
      <<start::binary-size(5), rest::binary>> = with_all_fields

      assert :zlib.gunzip([plain, [start] | rest]) == "abcdef"
    end

    for {title, flags, fields} <- [
          {"text flag", 1, ""},
          {"header checksum", 2, ""},
          {"extra field", 4, <<3, 0, 1, 0, 2>>},
          {"empty extra field", 4, <<0, 0>>},
          {"file name", 8, "name\0"},
          {"comment", 16, "comment\0"}
        ] do
      @flags flags
      @fields fields

      test title do
        stream = gzip(@flags, @fields, "abc")

        assert :zlib.gunzip(stream) == "abc"
      end
    end

    test "all fields, second stream", %{plain: plain, with_all_fields: with_all_fields} do
      assert :zlib.gunzip(plain <> with_all_fields) == "abcdef"
    end

    # A negative index counts from the end.
    for {title, stream, index, byte} <- [
          {"wrong first magic byte", :plain, 0, 0},
          {"wrong second magic byte", :plain, 1, 0},
          {"unknown method", :plain, 2, 7},
          {"reserved flag 0x20", :plain, 3, 0x20},
          {"reserved flag 0x40", :plain, 3, 0x40},
          {"reserved flag 0x80", :plain, 3, 0x80},
          # The time isn't used, so only the checksum of the header can tell.
          {"wrong header checksum", :with_all_fields, 4, 1},
          {"wrong checksum", :plain, -8, 0},
          {"wrong size", :plain, -4, 4}
        ] do
      @stream stream
      @index index
      @byte byte

      test "raises ErlangError: #{title}", context do
        stream = context[@stream]
        index = Integer.mod(@index, byte_size(stream))

        stream
        |> with_byte(index, @byte)
        |> assert_data_error(:gunzip)
      end
    end

    test "raises ErlangError: zero byte after the stream", %{plain: plain} do
      assert_data_error(plain <> <<0>>, :gunzip)
    end

    test "raises ErlangError: zlib stream" do
      "abc"
      |> :zlib.compress()
      |> assert_data_error(:gunzip)
    end

    test "raises ErlangError: match that reaches into the stream before", %{plain: plain} do
      # A match of 3 bytes at distance 1, with the checksum and size of "ccc"
      second =
        binary_part(plain, 0, 10) <>
          <<3, 2, 0, :erlang.crc32("ccc")::little-32, 3::little-32>>

      assert_data_error(plain <> second, :gunzip)
    end

    test "raises ErlangError if a stream with all fields is truncated anywhere", context do
      for size <- 1..(byte_size(context.with_all_fields) - 1) do
        cut = binary_part(context.with_all_fields, 0, size)

        assert_data_error(cut, :gunzip)
        assert_data_error(context.plain <> cut, :gunzip)
      end
    end
  end

  describe "uncompress/1, zlib header and checksum" do
    test "smaller window" do
      stream = pack("Hologram", 9)

      assert <<0x18, _rest::binary>> = stream
      assert :zlib.uncompress(stream) == "Hologram"
    end

    for {title, bytes, reason} <- [
          {"under 8 bytes", <<120, 32, 0, 0, 0, 5, 0>>, ":data_error"},
          {"wrong check bits", <<120, 157, 3, 0, 0, 0, 0, 1>>, ":data_error"},
          {"unknown method", <<119, 9, 3, 0, 0, 0, 0, 1>>, ":data_error"},
          {"too big window", <<136, 28, 3, 0, 0, 0, 0, 1>>, ":data_error"},
          {"wrong checksum", <<120, 156, 3, 0, 0, 0, 0, 2>>, ":data_error"},
          {"preset dictionary with a small id", <<120, 32, 0, 0, 0, 5, 0, 0>>,
           "{:need_dictionary, 5}"},
          {"preset dictionary with a high id", <<120, 32, 255, 2, 3, 4, 0, 0>>,
           "{:need_dictionary, 4278321924}"},
          {"preset dictionary and too big window", <<136, 60, 0, 0, 0, 5, 0, 0>>, ":data_error"},
          {"preset dictionary and wrong check bits", <<120, 33, 0, 0, 0, 5, 0, 0>>, ":data_error"}
        ] do
      @bytes bytes
      @reason reason

      test "raises ErlangError: #{title}" do
        assert_error ErlangError, "Erlang error: #{@reason}", {:zlib, :uncompress, [@bytes]}
      end
    end
  end

  test "uncompress/1, raises ArgumentError if the argument is not iodata" do
    for term <- @invalid_terms do
      assert_error ArgumentError, "argument error", {:zlib, :uncompress, [term]}
    end
  end

  for fun <- [:gunzip, :unzip] do
    @fun fun

    test "#{fun}/1, raises ArgumentError if the argument is not iodata" do
      for term <- @invalid_terms do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an iodata term"),
                     {:zlib, @fun, [term]}
      end
    end
  end

  for {fun, window_bits} <- [uncompress: 15, unzip: -15] do
    @fun fun
    @window_bits window_bits

    test "#{fun}/1, ignores bytes after the stream, also a second stream" do
      stream = pack("Hologram", @window_bits)

      for rest <- [<<0>>, "abc", stream] do
        assert apply(:zlib, @fun, [stream <> rest]) == "Hologram"
      end
    end
  end
end
