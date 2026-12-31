defmodule Hologram.Test.FilesFixture do
  @moduledoc false

  # A tree of files for tests that compare functions that read files on the BEAM and on the client.
  # Hologram.Test.BytecodeRunner.files_js/1 puts the same tree into the client's file system.

  # By the path in the tree. "many" is the only directory besides the tree itself with more than one
  # entry.
  @files %{
    "many/.hidden" => "hidden",
    "many/a.txt" => "a",
    "many/b.erl" => "b",
    "many/empty.txt" => "",
    "many/sub/c.txt" => "żółć\r\n😀",
    "many/zażółć 😀.txt" => <<255, 0, 128>>,
    "one/a.txt" => "line 1\nline 2\n"
  }

  @doc """
  Creates the tree in a new directory in the given one, and returns the directory's path, relative to
  the working directory. An absolute path of the system leads nowhere on the client.
  """
  @spec create!(Path.t()) :: Path.t()
  def create!(tmp_dir) do
    dir = Path.join(tmp_dir, "files")

    for {name, content} <- @files do
      path = Path.join(dir, name)

      path
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(path, content)
    end

    dir
    |> Path.join("empty")
    |> File.mkdir_p!()

    Path.relative_to_cwd(dir)
  end

  @doc """
  Returns the paths of the tree's files, as binaries and as charlists.
  """
  @spec file_paths(Path.t()) :: [Path.t()]
  def file_paths(dir) do
    names = Map.keys(@files) ++ ["./one/./a.txt", "one/../many//a.txt"]
    paths = for name <- names, do: "#{dir}/#{name}"

    paths ++ Enum.map(paths, &String.to_charlist/1)
  end

  @doc """
  Returns the paths of the tree's directories with at most one entry. Their listing is the same on both
  sides, while the order of the names in a longer one is up to the system.
  """
  @spec directory_paths(Path.t()) :: [Path.t()]
  def directory_paths(dir) do
    paths = for name <- ["empty", "empty/", "empty/.", "many/sub", "one"], do: "#{dir}/#{name}"

    [[String.to_charlist(dir), [~c"/one"]] | paths]
  end

  @doc """
  Returns paths that lead nowhere in the tree, and terms that aren't paths. No name is too long for
  the system, since the limit and the error are up to the browser on the client.
  """
  @spec wrong_paths(Path.t()) :: [term]
  def wrong_paths(dir) do
    names = [
      "missing",
      "missing/a.txt",
      "missing/../one/a.txt",
      "one/a.txt/",
      "one/a.txt/b",
      "one/a.txt/..",
      <<"one/", 255>>,
      "one/a\0.txt"
    ]

    paths = for name <- names, do: "#{dir}/" <> name

    paths ++ ["", ~c"", [dir, "/one/a.txt"], 123, {:a}]
  end
end
