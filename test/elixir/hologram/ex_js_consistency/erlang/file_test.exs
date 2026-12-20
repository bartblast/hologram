defmodule Hologram.ExJsConsistency.Erlang.FileTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/file_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  describe "get_cwd/0" do
    # The client has no file system yet, so it answers {:error, :enoent} (#1532),
    # whereas the server answers with its working directory.
    test "working directory" do
      assert {:ok, cwd} = :file.get_cwd()
      assert is_list(cwd)
    end
  end

  describe "native_name_encoding/0" do
    test "returns utf8" do
      assert :file.native_name_encoding() == :utf8
    end
  end

  describe "read_file_info/1" do
    test "binary path that doesn't exist" do
      assert :file.read_file_info("nonexistent_dir/file") == {:error, :enoent}
    end

    test "charlist path that doesn't exist" do
      assert :file.read_file_info(~c"nonexistent_dir/file") == {:error, :enoent}
    end

    test "atom path that doesn't exist" do
      assert :file.read_file_info(:nonexistent_file) == {:error, :enoent}
    end

    test "deep list path that doesn't exist" do
      assert :file.read_file_info([:nonexistent_, [~c"fi", :le]]) == {:error, :enoent}
    end

    test "improper list path with an atom tail" do
      assert :file.read_file_info([:nonexistent_ | :file]) == {:error, :enoent}
    end

    test "binary path that isn't valid UTF-8" do
      assert :file.read_file_info(<<255>>) == {:error, :enoent}
    end

    test "empty binary" do
      assert :file.read_file_info("") == {:error, :enoent}
    end

    test "empty list" do
      assert :file.read_file_info([]) == {:error, :enoent}
    end

    test "binary with a null character" do
      assert :file.read_file_info("a\0b") == {:error, :badarg}
    end

    test "charlist with a null character" do
      assert :file.read_file_info(~c"a\0b") == {:error, :badarg}
    end

    test "atom with a null character" do
      assert :file.read_file_info(:"a\0b") == {:error, :badarg}
    end

    test "list with an integer that isn't a code point" do
      assert :file.read_file_info([0xD800]) == {:error, :badarg}
    end

    test "list with a binary" do
      assert :file.read_file_info(["a"]) == {:error, :badarg}
    end

    test "improper list with an integer tail" do
      assert :file.read_file_info([97 | 98]) == {:error, :badarg}
    end

    test "bitstring that isn't a binary" do
      assert :file.read_file_info(<<5::size(3)>>) == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.read_file_info(1) == {:error, :badarg}
    end
  end

  describe "read_link/1" do
    test "binary path that doesn't exist" do
      assert :file.read_link("nonexistent_dir/link") == {:error, :enoent}
    end

    test "charlist path that doesn't exist" do
      assert :file.read_link(~c"nonexistent_dir/link") == {:error, :enoent}
    end

    test "atom path that doesn't exist" do
      assert :file.read_link(:nonexistent_link) == {:error, :enoent}
    end

    test "deep list path that doesn't exist" do
      assert :file.read_link([:nonexistent_, [~c"li", :nk]]) == {:error, :enoent}
    end

    test "improper list path with an atom tail" do
      assert :file.read_link([:nonexistent_ | :link]) == {:error, :enoent}
    end

    test "binary path that isn't valid UTF-8" do
      assert :file.read_link(<<255>>) == {:error, :enoent}
    end

    test "empty binary" do
      assert :file.read_link("") == {:error, :enoent}
    end

    test "empty list" do
      assert :file.read_link([]) == {:error, :enoent}
    end

    test "binary with a null character" do
      assert :file.read_link("a\0b") == {:error, :badarg}
    end

    test "charlist with a null character" do
      assert :file.read_link(~c"a\0b") == {:error, :badarg}
    end

    test "atom with a null character" do
      assert :file.read_link(:"a\0b") == {:error, :badarg}
    end

    test "list with an integer that isn't a code point" do
      assert :file.read_link([0xD800]) == {:error, :badarg}
    end

    test "list with a binary" do
      assert :file.read_link(["a"]) == {:error, :badarg}
    end

    test "improper list with an integer tail" do
      assert :file.read_link([97 | 98]) == {:error, :badarg}
    end

    test "bitstring that isn't a binary" do
      assert :file.read_link(<<5::size(3)>>) == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.read_link(1) == {:error, :badarg}
    end
  end
end
