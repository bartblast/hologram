defmodule Hologram.Compiler.Bytecode.Differential.FileTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.FilesFixture

  # What the calls reach besides the module itself.
  @other_modules [
    :elixir_utils,
    :erl_posix_msg,
    :file,
    :filename,
    :lists,
    :unicode,
    Enum,
    File.Error,
    File.Stat,
    IO,
    Inspect.Opts,
    Kernel,
    Keyword,
    List,
    Path,
    String.Chars,
    String.Chars.Atom,
    String.Chars.BitString,
    String.Chars.List,
    UnicodeConversionError
  ]

  # File.read/2 and File.read!/2 were added in Elixir 1.20.
  @read_with_opts if Version.match?(System.version(), ">= 1.20.0"),
                    do: [read: 2, read!: 2],
                    else: []

  @moduletag :tmp_dir

  # The run calls each function on the BEAM too, so the ones that write aren't here.
  # test/elixir/hologram/compiler/bytecode/differential/file_changes_test.exs has those, and
  # test/elixir/hologram/compiler/bytecode/differential/file_calls_test.exs the ones that give a stat,
  # use the working directory or list one with several entries.
  @tag :skip_on_windows
  test "File", %{tmp_dir: tmp_dir} do
    dir = FilesFixture.create!(tmp_dir)
    files = FilesFixture.file_paths(dir)
    directories = FilesFixture.directory_paths(dir)
    paths = files ++ directories ++ FilesFixture.wrong_paths(dir)
    args = Enum.map(paths, &[&1])

    only =
      @read_with_opts ++
        [
          dir?: 1,
          dir?: 2,
          exists?: 1,
          exists?: 2,
          ls: 1,
          ls!: 1,
          read: 1,
          read!: 1,
          regular?: 1,
          regular?: 2
        ]

    raw_args = for path <- paths, opts <- [[], [:raw]], do: [path, opts]
    empty_opts_args = Enum.map(paths, &[&1, []])
    otp_opts = BytecodeRunner.otp_module_opts([:file])

    # A function that waits raises in code that can't.
    assert_module_runs_like_beam(File, tmp_dir,
      args:
        Map.new(only, fn
          {_name, 1} = function -> {function, args}
          {name, 2} = function when name in [:read, :read!] -> {function, empty_opts_args}
          function -> {function, raw_args}
        end),
      only: only,
      other_modules: @other_modules,
      pausable: :listed,
      ported: Keyword.fetch!(otp_opts, :ported),
      setup_js: BytecodeRunner.files_js(dir)
    )
  end
end
