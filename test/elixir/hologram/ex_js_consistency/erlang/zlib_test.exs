defmodule Hologram.ExJsConsistency.Erlang.ZlibTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/zlib_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  defp assert_data_error(data, fun \\ :gunzip) do
    assert_error ErlangError, "Erlang error: :data_error", {:zlib, fun, [data]}
  end

  defp pack(data, window_bits, level \\ :default) do
    stream = :zlib.open()
    :ok = :zlib.deflateInit(stream, level, :deflated, window_bits, 8, :default)
    packed = :zlib.deflate(stream, data, :finish)
    :ok = :zlib.close(stream)

    IO.iodata_to_binary(packed)
  end

  defp with_byte(file, index, byte) do
    <<start::binary-size(^index), _byte, rest::binary>> = file

    <<start::binary, byte, rest::binary>>
  end

  describe "gunzip/1" do
    setup do
      [gzip_file: :zlib.gzip("")]
    end

    test "raises ErlangError if there are no bytes" do
      assert_data_error("")
      assert_data_error([])
    end

    test "raises ErlangError if the data is of another kind", %{gzip_file: file} do
      assert_data_error("some text that is long enough")
      assert_data_error(with_byte(file, 0, 0))
      assert_data_error(with_byte(file, 1, 0))
      assert_data_error(with_byte(file, 2, 7))
      assert_data_error(with_byte(file, 3, 0x20))
    end

    test "raises ErlangError if the file is cut at any point", %{gzip_file: file} do
      for size <- 1..(byte_size(file) - 1) do
        file
        |> binary_part(0, size)
        |> assert_data_error()
      end
    end

    test "raises ErlangError for an iolist of another kind of data" do
      assert_data_error([97, ["bc"]])
      assert_data_error(["a" | "b"])
    end

    test "raises ArgumentError if the argument is not iodata", %{gzip_file: file} do
      for term <- [:abc, 1, <<1::1>>, [256], [file, :abc]] do
        assert_error ArgumentError,
                     build_argument_error_msg(1, "not an iodata term"),
                     {:zlib, :gunzip, [term]}
      end
    end

    # The client-only test "raises a not yet ported error for gzip data" has no counterpart here.
  end

  # Not iodata
  @invalid_terms [:abc, 1, <<1::1>>, [256], ["abc", :abc]]

  @text String.duplicate("item 1, item 4, item 9, ", 20)

  # The cases with the same expected result for both functions, with the window bits that make a
  # stream for the function, and the size of the checksum after the blocks.
  for {fun, window_bits, checksum_size} <- [{:uncompress, 15, 4}, {:unzip, -15, 0}] do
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

      test "ignores bytes after the stream, also a second stream" do
        stream = pack(@text, @window_bits)

        for rest <- [<<0>>, "abc", stream] do
          assert apply(:zlib, @fun, [stream <> rest]) == @text
        end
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

      # The client-only tests "doubles the output's buffer when it grows, also for a large output" and
      # "raises SystemLimitError if the engine can't allocate" have no counterparts here, and neither
      # has "doesn't change a JavaScript error thrown while the iodata is read" of uncompress/1.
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

  test "uncompress/1 raises ArgumentError if the argument is not iodata" do
    for term <- @invalid_terms do
      assert_error ArgumentError, "argument error", {:zlib, :uncompress, [term]}
    end
  end

  test "unzip/1 raises ArgumentError if the argument is not iodata" do
    for term <- @invalid_terms do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "not an iodata term"),
                   {:zlib, :unzip, [term]}
    end
  end
end
