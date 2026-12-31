defmodule Hologram.ExJsConsistency.Erlang.ZlibTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/zlib_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  defp assert_data_error(data) do
    assert_error ErlangError, "Erlang error: :data_error", {:zlib, :gunzip, [data]}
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
end
