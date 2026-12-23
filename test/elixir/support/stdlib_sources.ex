defmodule Hologram.Test.StdlibSources do
  @moduledoc false

  # Fetches the Erlang/OTP and Elixir sources of the running versions, which hold the test suites
  # of their standard libraries and of Erlang's emulator. Runs on Unix only, one run per checkout
  # at a time.

  alias Hologram.Reflection

  @type kind :: :elixir | :otp

  @doc """
  Returns the dir with the sources, downloading them first when the dir doesn't exist yet. Of
  OTP's sources only `erts/emulator/test` and `lib/stdlib/test` are kept, and symlinks are left
  out. Options:

    * `:dir` - the dir the sources go to (default: one per kind and version in the project's tmp
      dir)
    * `:url` - the URL of the gzipped tarball, which holds the sources in one top-level dir
      (default: the GitHub one of the version's tag)
    * `:version` - the version to fetch (default: the running one)
  """
  @spec fetch!(kind, keyword) :: Path.t()
  def fetch!(kind, opts \\ []) do
    version = Keyword.get_lazy(opts, :version, fn -> version(kind) end)

    dir =
      Keyword.get_lazy(opts, :dir, fn ->
        Path.join([Reflection.tmp_dir(), "stdlib_sources", dir_name(kind, version)])
      end)

    if !File.dir?(dir) do
      url = Keyword.get_lazy(opts, :url, fn -> url(kind, version) end)
      download!(kind, url, dir)
    end

    dir
  end

  @doc """
  Returns the full version of the running Erlang/OTP, like `"28.5.0.5"`, or Elixir.
  """
  @spec version(kind) :: String.t()
  def version(:elixir), do: System.version()

  def version(:otp) do
    [:code.root_dir(), "releases", :erlang.system_info(:otp_release), "OTP_VERSION"]
    |> Path.join()
    |> File.read!()
    |> String.trim()
  end

  # The sources are put together in a dir of their own, which is renamed once it's complete, so an
  # interrupted fetch never leaves a part of them in the final dir.
  defp download!(kind, url, dir) do
    partial_dir = dir <> ".partial"
    tarball_path = Path.join(partial_dir, "sources.tar.gz")
    extract_dir = Path.join(partial_dir, "extracted")

    File.rm_rf!(partial_dir)
    File.mkdir_p!(extract_dir)

    try do
      curl!(url, tarball_path)
      extract!(kind, tarball_path, extract_dir)

      [top_level_dir] = File.ls!(extract_dir)

      extract_dir
      |> Path.join(top_level_dir)
      |> File.rename!(dir)
    after
      File.rm_rf!(partial_dir)
    end
  end

  # The time limits are in seconds and hold for each attempt, so a stalled download is tried again.
  defp curl!(url, path) do
    limits = ["--connect-timeout", "30", "--max-time", "120", "--retry", "3"]

    {output, status} =
      System.cmd("curl", ["-fsSL"] ++ limits ++ ["-o", path, url], stderr_to_stdout: true)

    if status != 0 do
      raise "downloading #{url} failed with curl's exit status #{status}:\n#{output}"
    end
  end

  defp extract!(kind, tarball_path, extract_dir) do
    tarball = String.to_charlist(tarball_path)
    {:ok, entries} = :erl_tar.table(tarball, [:compressed, :verbose])

    # OTP 28 refuses to extract a symlink whose target starts with "..", like OTP's tty.cover.
    files =
      for {name, type, _size, _mtime, _mode, _uid, _gid} <- entries,
          type != :symlink,
          keep?(kind, to_string(name)),
          do: name

    :ok =
      :erl_tar.extract(tarball, [
        :compressed,
        cwd: String.to_charlist(extract_dir),
        files: files
      ])
  end

  # OTP's name says which test dirs are kept, so that a dir fetched when fewer were isn't reused.
  defp dir_name(:elixir, version), do: "elixir-#{version}"
  defp dir_name(:otp, version), do: "otp-#{version}-stdlib-erts"

  # Elixir's test helper reads files outside the test dir, so its whole tree is kept.
  defp keep?(:elixir, _name), do: true
  defp keep?(:otp, name), do: name =~ ~r"^[^/]+/(erts/emulator|lib/stdlib)/test/"

  defp url(:elixir, version),
    do: "https://github.com/elixir-lang/elixir/archive/refs/tags/v#{version}.tar.gz"

  defp url(:otp, version),
    do: "https://github.com/erlang/otp/archive/refs/tags/OTP-#{version}.tar.gz"
end
