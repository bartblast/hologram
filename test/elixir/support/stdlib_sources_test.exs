defmodule Hologram.Test.StdlibSourcesTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.StdlibSources

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    tarball_path = Path.join(tmp_dir, "fixture.tar.gz")

    link_path = Path.join(tmp_dir, "link")
    File.ln_s!("../../../lib/kernel/test/tty.cover", link_path)

    files = [
      {~c"top-1.2.3/README.md", "readme"},
      {~c"top-1.2.3/erts/emulator/beam/bif.c", "c source"},
      {~c"top-1.2.3/erts/emulator/test/tuple_SUITE.erl", "emulator suite"},
      {~c"top-1.2.3/lib/stdlib/src/lists.erl", "source"},
      {~c"top-1.2.3/lib/stdlib/test/lists_SUITE.erl", "suite"},
      {~c"top-1.2.3/lib/stdlib/test/lists_SUITE_data/data.txt", "data"},
      {~c"top-1.2.3/lib/stdlib/test/tty.cover", String.to_charlist(link_path)}
    ]

    tarball_path
    |> String.to_charlist()
    |> :erl_tar.create(files, [:compressed])

    parent_dir = Path.join(tmp_dir, "sources")

    [
      dir: Path.join(parent_dir, "fetched"),
      parent_dir: parent_dir,
      url: "file://#{tarball_path}"
    ]
  end

  describe "fetch!/2" do
    test "keeps only the emulator and stdlib tests of OTP", %{dir: dir, url: url} do
      assert fetch!(:otp, dir: dir, url: url) == dir

      assert files_in(dir) == [
               "erts/emulator/test/tuple_SUITE.erl",
               "lib/stdlib/test/lists_SUITE.erl",
               "lib/stdlib/test/lists_SUITE_data/data.txt"
             ]

      suite_path = Path.join(dir, "lib/stdlib/test/lists_SUITE.erl")

      assert File.read!(suite_path) == "suite"
    end

    # OTP 28 raises on the symlink when it's extracted, while OTP 29 creates it.
    test "leaves symlinks out", %{dir: dir, url: url} do
      fetch!(:otp, dir: dir, url: url)

      link_path = Path.join(dir, "lib/stdlib/test/tty.cover")

      assert File.read_link(link_path) == {:error, :enoent}
    end

    test "keeps the whole tree of Elixir", %{dir: dir, url: url} do
      assert fetch!(:elixir, dir: dir, url: url) == dir

      assert files_in(dir) == [
               "README.md",
               "erts/emulator/beam/bif.c",
               "erts/emulator/test/tuple_SUITE.erl",
               "lib/stdlib/src/lists.erl",
               "lib/stdlib/test/lists_SUITE.erl",
               "lib/stdlib/test/lists_SUITE_data/data.txt"
             ]
    end

    test "leaves only the sources behind", %{dir: dir, parent_dir: parent_dir, url: url} do
      fetch!(:elixir, dir: dir, url: url)

      assert File.ls!(parent_dir) == ["fetched"]
    end

    test "downloads nothing when the dir exists", %{dir: dir, url: url} do
      fetch!(:elixir, dir: dir, url: url)

      assert fetch!(:elixir, dir: dir, url: "file:///nonexistent.tar.gz") == dir
      assert "README.md" in files_in(dir)
    end

    test "starts over after an interrupted fetch", %{dir: dir, parent_dir: parent_dir, url: url} do
      leftover_dir = Path.join([dir <> ".partial", "extracted", "leftover"])
      File.mkdir_p!(leftover_dir)

      fetch!(:elixir, dir: dir, url: url)

      assert "README.md" in files_in(dir)
      assert File.ls!(parent_dir) == ["fetched"]
    end

    test "raises and leaves no dir when the download fails", %{dir: dir, parent_dir: parent_dir} do
      url = "file:///nonexistent.tar.gz"

      error = assert_raise RuntimeError, fn -> fetch!(:otp, dir: dir, url: url) end

      assert error.message =~ "downloading #{url} failed"
      assert error.message =~ "curl: ("
      assert File.ls!(parent_dir) == []
    end
  end

  describe "version/1" do
    test "gives the full version of the running OTP" do
      assert version(:otp) =~ ~r/^#{:erlang.system_info(:otp_release)}(\.\d+)+$/
    end

    test "gives the version of the running Elixir" do
      assert version(:elixir) == System.version()
    end
  end

  defp files_in(dir) do
    dir
    |> Path.join("**")
    |> Path.wildcard()
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(&Path.relative_to(&1, dir))
  end
end
