defmodule Hologram.Compiler.Bytecode.Differential.ZlibTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner, only: [assert_runs_like_beam: 4]
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  # What the BEAM compresses to depends on the zlib it's linked to, so the functions that compress run
  # in a test of their own, which compares what their output unpacks to.
  @compressing_functions [compress: 1, gzip: 1, zip: 1]

  @text String.duplicate("item 1, item 4, item 9, ", 20)

  @datas ["", "Hologram", @text, String.duplicate("a", 100_000)]

  # Terms that aren't iodata, and data in no format
  @invalid_args [[:abc], [<<1::1>>], [[256]], [""], [[]], ["some text"]]

  # A stream, an iolist with bytes after the stream, and streams that are cut or damaged
  defp stream_args(stream) do
    size = byte_size(stream)
    <<start::binary-size(^size - 6), byte, rest::binary>> = stream

    [
      [stream],
      [[stream, "abc"]],
      [binary_part(stream, 0, div(size, 2))],
      [<<start::binary, Bitwise.bxor(byte, 0xFF), rest::binary>>]
    ]
  end

  test ":zlib", %{tmp_dir: tmp_dir} do
    gzipped = :zlib.gzip(@text)

    gunzip_args =
      Enum.flat_map(@datas, &stream_args(:zlib.gzip(&1 <> "end"))) ++
        [[:zlib.gzip("")], [gzipped <> gzipped], [[gzipped, :zlib.gzip("") | gzipped]]]

    uncompress_args =
      Enum.flat_map(@datas, &stream_args(:zlib.compress(&1 <> "end"))) ++
        [[:zlib.compress("")], [<<120, 32, 255, 2, 3, 4, 0, 0>>]]

    unzip_args = Enum.flat_map(@datas, &stream_args(:zlib.zip(&1 <> "endend")))

    assert_module_runs_like_beam(:zlib, tmp_dir,
      args: %{
        {:gunzip, 1} => gunzip_args ++ @invalid_args,
        {:uncompress, 1} => uncompress_args ++ @invalid_args,
        {:unzip, 1} => [[:zlib.zip("")] | unzip_args] ++ @invalid_args
      },
      # on_load/0 loads the NIFs, and the VM has done it already.
      only:
        :zlib.module_info(:exports) --
          [{:module_info, 0}, {:module_info, 1}, {:on_load, 0} | @compressing_functions],
      ported: [{:zlib, :gunzip, 1}, {:zlib, :uncompress, 1}, {:zlib, :unzip, 1}],
      skipped: [
        # every call reaches open_nif/0, which isn't ported
        open: 0,
        # these take a stream, which only open/0 makes
        close: 1,
        deflate: 2,
        deflate: 3,
        deflateEnd: 1,
        deflateInit: 1,
        deflateInit: 2,
        deflateInit: 6,
        deflateParams: 3,
        deflateReset: 1,
        deflateSetDictionary: 2,
        inflate: 2,
        inflate: 3,
        inflateEnd: 1,
        inflateGetDictionary: 1,
        inflateInit: 1,
        inflateInit: 2,
        inflateInit: 3,
        inflateReset: 1,
        inflateSetDictionary: 2,
        safeInflate: 2,
        set_controlling_process: 2
      ]
    )
  end

  test ":zlib functions that compress", %{tmp_dir: tmp_dir} do
    source = """
    -module(zlib_round_trips).
    -export([compress/1, gzip/1, zip/1]).

    compress(Data) -> zlib:uncompress(zlib:compress(Data)).
    gzip(Data) -> zlib:gunzip(zlib:gzip(Data)).
    zip(Data) -> zlib:unzip(zlib:zip(Data)).
    """

    iolists = [[], [?a, ["b", ""] | "c"], [@text, [@text]]]
    args = Enum.map(@datas ++ iolists, &[&1]) ++ @invalid_args
    calls = for {name, 1} <- @compressing_functions, arg_list <- args, do: {name, arg_list}

    assert_runs_like_beam(source, calls, tmp_dir, [])
  end
end
