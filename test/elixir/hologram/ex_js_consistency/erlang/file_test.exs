defmodule Hologram.ExJsConsistency.Erlang.FileTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/file_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  alias Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module4

  @moduletag :consistency

  describe "format_error/1" do
    test "badarg" do
      assert :file.format_error(:badarg) == ~c"bad argument"
    end

    test "system_limit" do
      assert :file.format_error(:system_limit) ==
               ~c"a system limit was hit, probably not enough ports"
    end

    test "terminated" do
      assert :file.format_error(:terminated) == ~c"the file server process is terminated"
    end

    test "script that returned no value" do
      assert :file.format_error({1, :file, :undefined_script}) ==
               ~c"no value returned from script"
    end

    test "failed evaluation, with the class" do
      expected =
        Enum.concat([
          [~c"1" | ~c": evaluation failed with reason "],
          [~c"error", ?:, ~c"a" | ~c" and stacktrace "],
          [~c"[]"]
        ])

      assert :file.format_error({1, :file, {:error, :a, []}}) == expected
    end

    test "failed evaluation, without the class" do
      expected =
        Enum.concat([
          [~c"x" | ~c": evaluation failed with reason "],
          [[?{, [~c"a", ?,, ~c"1"], ?}] | ~c" and stacktrace "],
          [[?[, [~c"2"], ?]]]
        ])

      assert :file.format_error({:x, :file, {{:a, 1}, [2]}}) == expected
    end

    test "another reason of the file module" do
      assert :file.format_error({1, :file, :badarg}) == [~c"1", ?:, ?\s, ~c"bad argument"]
    end

    test "module that gives a string" do
      assert :file.format_error({1, Module4, ~c"aż"}) == [~c"1", ?:, ?\s, ~c"aż"]
    end

    test "module that gives an empty string" do
      assert :file.format_error({1, Module4, []}) == [~c"1", ?:, ?\s, []]
    end

    test "module that gives a binary" do
      assert :file.format_error({1, Module4, "aż"}) == [~c"1", ?:, ?\s, ~c"aż"]
    end

    test "module that gives a binary that isn't UTF-8" do
      assert :file.format_error({1, Module4, <<?a, 197>>}) == [~c"1", ?:, ?\s, [?a, 197]]
    end

    test "module that gives a nested list" do
      text = [?a, ["ż", ~c"c", []], <<200>>]

      assert :file.format_error({1, Module4, text}) ==
               [~c"1", ?:, ?\s, [?a, [~c"ż", ~c"c", []], [200]]]
    end

    test "module that gives an improper list with a binary tail" do
      assert :file.format_error({1, Module4, [?a | "bż"]}) == [~c"1", ?:, ?\s, ~c"abż"]
      assert :file.format_error({1, Module4, [?a | <<255>>]}) == [~c"1", ?:, ?\s, [?a, 255]]
    end

    test "module that gives a list with integers that aren't code points" do
      assert :file.format_error({1, Module4, [0x110000, 0xD800, 2 ** 70]}) ==
               [~c"1", ?:, ?\s, [0x110000, 0xD800, 2 ** 70]]
    end

    test "module that gives an atom" do
      assert :file.format_error({1, Module4, :aż}) == [~c"1", ?:, ?\s, ?a, ?ż]
    end

    test "module that gives a deeply nested list" do
      text = Enum.reduce(1..50_000, ~c"a", fn _level, acc -> [acc] end)

      assert :file.format_error({1, Module4, text}) == [~c"1", ?:, ?\s, text]
    end

    test "module that gives a text that can't be printed" do
      for text <- [1, 1.5, %{}, <<1::size(3)>>, [-1], [:a], [[1.5]], [?a | ?b], [?a | :b]] do
        assert_error ArgumentError, "argument error", fn ->
          :file.format_error({1, Module4, text})
        end
      end
    end

    test "module that isn't loaded" do
      expected_msg =
        "function :nomod.format_error/1 is undefined (module :nomod is not available)"

      assert_error UndefinedFunctionError, expected_msg, fn ->
        :file.format_error({1, :nomod, 1})
      end
    end

    test "module that isn't an atom" do
      expected_msg =
        "you attempted to apply a function on 2. Modules (the first argument of apply) must always be an atom"

      assert_error ArgumentError, expected_msg, fn ->
        :file.format_error({1, 2, 3})
      end
    end
  end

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
