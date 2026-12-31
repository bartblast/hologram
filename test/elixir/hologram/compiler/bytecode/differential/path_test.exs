defmodule Hologram.Compiler.Bytecode.Differential.PathTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.FilesFixture

  # What the calls reach besides the module itself.
  @other_modules [
    :file,
    :filelib,
    :filename,
    :lists,
    :ordsets,
    :os,
    :re,
    :unicode,
    Access,
    ArgumentError,
    Enum,
    IO,
    Keyword,
    List,
    Path.Wildcard,
    String.Chars,
    String.Chars.Atom,
    String.Chars.BitString,
    String.Chars.List,
    UnicodeConversionError
  ]

  @moduletag :tmp_dir

  @tag :skip_on_windows
  test "Path functions that read files", %{tmp_dir: tmp_dir} do
    dir = FilesFixture.create!(tmp_dir)
    otp_opts = BytecodeRunner.otp_module_opts([:file, :re])

    patterns =
      for pattern <- [
            "*",
            "many/*",
            "many/.*",
            "**/*.txt",
            "{one,many}/a.*",
            "m*/[ab].???",
            "one/a.txt",
            "x*"
          ],
          do: "#{dir}/#{pattern}"

    wrong_patterns = ["#{dir}/a\0*", <<dir::binary, "/", 255, "*">>, ~c"*" ++ [-1], 123, {:a}]
    paths = patterns ++ [String.to_charlist("#{dir}/many/*"), [dir, "/one/*"]] ++ wrong_patterns

    # The terms the run makes up are left out: one like ~c"*" lists the working directory, which is
    # "/$hologram/files" on the client. A function that waits raises in code that can't.
    assert_module_runs_like_beam(Path, tmp_dir,
      args: %{
        {:wildcard, 1} => Enum.map(paths, &[&1]),
        {:wildcard, 2} =>
          for(
            path <- paths,
            opts <- [[], [match_dot: false], [match_dot: true]],
            do: [path, opts]
          )
      },
      calls: 0,
      only: [wildcard: 1, wildcard: 2],
      other_modules: @other_modules,
      pausable: :listed,
      ported: Keyword.fetch!(otp_opts, :ported),
      setup_js: BytecodeRunner.files_js(dir)
    )
  end
end
